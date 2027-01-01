// ─────────────────────────────────────────────────────────────
// generate-chit/index.ts — Supabase Edge Function
// Generates a warehouse chit PDF (NO pricing) and uploads to Storage
// ─────────────────────────────────────────────────────────────
import { serve } from 'https://deno.land/std@0.177.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { PDFDocument, rgb, StandardFonts, PDFPage, PDFFont } from 'https://esm.sh/pdf-lib@1.17.1'

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}

serve(async (req: Request) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })

  try {
    const supabase = createClient(
      Deno.env.get('SUPABASE_URL')!,
      Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
    )

    // ── Verify caller JWT & role ──────────────────────────────
    const authHeader = req.headers.get('Authorization')
    if (!authHeader) {
      return new Response(JSON.stringify({ error: 'Missing Authorization header' }), {
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        status: 401,
      })
    }
    const token = authHeader.replace(/^Bearer\s+/i, '')
    const { data: { user }, error: authErr } = await supabase.auth.getUser(token)
    if (authErr || !user) {
      return new Response(JSON.stringify({ error: 'Unauthorized' }), {
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        status: 401,
      })
    }
    const { data: profile } = await supabase
      .from('profiles')
      .select('role, is_active')
      .eq('id', user.id)
      .maybeSingle()

    if (!profile || !profile.is_active || !['admin', 'accountant'].includes(profile.role)) {
      return new Response(JSON.stringify({ error: 'Forbidden: admin or accountant role required' }), {
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        status: 403,
      })
    }

    const { order_id } = await req.json()
    if (!order_id) throw new Error('order_id is required')

    // Fetch order + line items with brand/series/variant names
    const { data: order, error: orderErr } = await supabase
      .from('orders')
      .select(`
        id,
        status, invoice_stage, current_price_revision,
        created_at,
        customers(name, address, phone),
        order_line_items(
          id,
          qty,
          variants(name, std_pkg_qty, series(name, brands(name)))
        )
      `)
      .eq('id', order_id)
      .single()

    if (orderErr) throw orderErr
    if (!order) throw new Error('Order not found')

    if (order.invoice_stage || !['SUBMITTED', 'CHIT_GENERATED'].includes(order.status as string)) {
      return new Response(
        JSON.stringify({ error: `Cannot generate chit for order in status ${order.status}` }),
        { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 409 }
      )
    }

    const lineItemsCheck = (order.order_line_items as Array<Record<string, unknown>>) ?? []
    if (lineItemsCheck.length === 0) {
      return new Response(
        JSON.stringify({ error: 'Cannot generate chit for an empty order' }),
        { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 400 }
      )
    }

    // ── Build PDF ──────────────────────────────────────────────
    const pdfDoc = await PDFDocument.create()
    let page: PDFPage = pdfDoc.addPage([595, 842]) // A4
    const font = await pdfDoc.embedFont(StandardFonts.Helvetica)
    const boldFont = await pdfDoc.embedFont(StandardFonts.HelveticaBold)
    const { width, height } = page.getSize()

    const margin = 40
    let y = height - margin

    const drawTableHeader = (targetPage: PDFPage, curY: number): number => {
      targetPage.drawRectangle({ x: margin, y: curY - 4, width: width - margin * 2, height: 22, color: rgb(0.05, 0.11, 0.17) })
      targetPage.drawText('#', { x: margin + 4, y: curY + 2, font: boldFont, size: 9, color: rgb(1, 1, 1) })
      targetPage.drawText('Brand', { x: margin + 22, y: curY + 2, font: boldFont, size: 9, color: rgb(1, 1, 1) })
      targetPage.drawText('Series', { x: margin + 95, y: curY + 2, font: boldFont, size: 9, color: rgb(1, 1, 1) })
      targetPage.drawText('Variant Description', { x: margin + 225, y: curY + 2, font: boldFont, size: 9, color: rgb(1, 1, 1) })
      targetPage.drawText('Std Pkg', { x: margin + 425, y: curY + 2, font: boldFont, size: 9, color: rgb(1, 1, 1) })
      targetPage.drawText('Qty', { x: margin + 475, y: curY + 2, font: boldFont, size: 9, color: rgb(1, 1, 1) })
      return curY - 26
    }

    // Header
    page.drawText('JAY POLYMERS', { x: margin, y, font: boldFont, size: 20, color: rgb(0.05, 0.11, 0.17) })
    y -= 20
    page.drawText('WAREHOUSE CHIT', { x: margin, y, font: boldFont, size: 14, color: rgb(0.91, 0.63, 0.12) })
    y -= 16
    page.drawLine({ start: { x: margin, y }, end: { x: width - margin, y }, thickness: 1.5, color: rgb(0.91, 0.63, 0.12) })
    y -= 20

    // Order info
    const customer = Array.isArray(order.customers) ? order.customers[0] : order.customers
    if (!customer?.name) throw new Error('Missing customer')
    const createdAt = new Date(order.created_at).toLocaleDateString('en-IN', { day: '2-digit', month: 'short', year: 'numeric' })
    page.drawText(`Order ID: ${order.id.substring(0, 8).toUpperCase()}`, { x: margin, y, font: boldFont, size: 10, color: rgb(0.1, 0.2, 0.3) })
    page.drawText(`Date: ${createdAt}`, { x: 350, y, font, size: 10, color: rgb(0.3, 0.4, 0.5) })
    y -= 16
    page.drawText(`Customer: ${customer.name}`, { x: margin, y, font: boldFont, size: 11, color: rgb(0.1, 0.2, 0.3) })
    y -= 14
    if (customer.phone) {
      page.drawText(`Phone: ${customer.phone}`, { x: margin, y, font, size: 10, color: rgb(0.4, 0.5, 0.6) })
      y -= 14
    }
    y -= 10

    // Table header
    y = drawTableHeader(page, y)

    // Helper to wrap text into array of lines based on max width
    const wrapText = (text: string, maxWidth: number, fontObj: PDFFont, fontSize: number): string[] => {
      const words = text.split(' ')
      const lines: string[] = []
      let currentLine = ''
      for (const word of words) {
        const testLine = currentLine ? `${currentLine} ${word}` : word
        if (fontObj.widthOfTextAtSize(testLine, fontSize) <= maxWidth) {
          currentLine = testLine
        } else {
          if (currentLine) lines.push(currentLine)
          currentLine = word
        }
      }
      if (currentLine) lines.push(currentLine)
      return lines.length ? lines : [text]
    }

    // Table rows
    const lineItems = order.order_line_items as Array<Record<string, unknown>>
    let rowNum = 1
    for (const item of lineItems) {
      const variant = item.variants as Record<string, unknown>
      const series = variant.series as Record<string, unknown>
      const brand = series.brands as Record<string, string>

      const seriesLines = wrapText((series.name as string) ?? '', 125, font, 8.5)
      const variantLines = wrapText((variant.name as string) ?? '', 195, font, 8.5)
      const maxLines = Math.max(seriesLines.length, variantLines.length, 1)
      const rowHeight = Math.max(22, maxLines * 11 + 6)

      // New page before drawing row if it would overflow
      if (y - rowHeight < 80) {
        page = pdfDoc.addPage([595, 842])
        y = page.getSize().height - margin
        y = drawTableHeader(page, y)
      }

      const isEven = rowNum % 2 === 0
      if (isEven) {
        page.drawRectangle({ x: margin, y: y - rowHeight + 16, width: width - margin * 2, height: rowHeight, color: rgb(0.96, 0.97, 0.99) })
      }

      page.drawText(`${rowNum}`, { x: margin + 4, y, font, size: 8.5, color: rgb(0.2, 0.3, 0.4) })
      page.drawText(brand.name ?? '', { x: margin + 22, y, font, size: 8.5, color: rgb(0.2, 0.3, 0.4) })

      let curY = y
      for (const line of seriesLines) {
        page.drawText(line, { x: margin + 95, y: curY, font, size: 8.5, color: rgb(0.2, 0.3, 0.4) })
        curY -= 11
      }

      curY = y
      for (const line of variantLines) {
        page.drawText(line, { x: margin + 225, y: curY, font: boldFont, size: 8.5, color: rgb(0.1, 0.2, 0.3) })
        curY -= 11
      }

      page.drawText(`${variant.std_pkg_qty ?? 1}`, { x: margin + 425, y, font, size: 8.5, color: rgb(0.4, 0.5, 0.6) })
      page.drawText(`${item.qty}`, { x: margin + 475, y, font: boldFont, size: 10.5, color: rgb(0.05, 0.11, 0.17) })

      y -= rowHeight + 4
      rowNum++
    }

    if (y < 90) {
      page = pdfDoc.addPage([595, 842])
      y = page.getSize().height - margin
    }

    y -= 20
    page.drawLine({ start: { x: margin, y }, end: { x: width - margin, y }, thickness: 0.5, color: rgb(0.7, 0.8, 0.9) })
    y -= 14
    page.drawText('* This chit is for warehouse use only. No pricing information.', {
      x: margin, y, font, size: 9, color: rgb(0.6, 0.6, 0.6)
    })
    y -= 12
    const issuerRole = profile.role === 'admin' ? 'Admin' : 'Accountant'
    page.drawText(`Authorised by ${issuerRole} — Jay Polymers`, { x: margin, y, font, size: 9, color: rgb(0.6, 0.6, 0.6) })

    const pdfBytes = await pdfDoc.save()

    // ── Upload to Storage ──────────────────────────────────────
    const fileName = `chits/${order_id}_chit_${Date.now()}.pdf`
    const { error: uploadErr } = await supabase.storage
      .from('chits')
      .upload(fileName, pdfBytes, { contentType: 'application/pdf', upsert: true })
    if (uploadErr) throw uploadErr

    // Generate short-lived signed URL for immediate printing (5 min)
    const { data: signedData, error: signedErr } = await supabase.storage
      .from('chits')
      .createSignedUrl(fileName, 300)
    if (signedErr) throw signedErr

    // Store storage object path (non-expiring) in orders.chit_pdf_url
    const { error: updateErr } = await supabase.from('orders').update({
      status: 'CHIT_GENERATED',
      chit_pdf_url: fileName,
      chit_generated_at: new Date().toISOString(),
    }).eq('id', order_id).eq('status', order.status).eq('current_price_revision', order.current_price_revision).is('invoice_stage', null).select('id').single()
    if (updateErr) throw updateErr

    return new Response(
      JSON.stringify({ chit_url: signedData.signedUrl, storage_path: fileName }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 200 }
    )
  } catch (err) {
    console.error(err)
    return new Response(
      JSON.stringify({ error: (err as Error).message }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 500 }
    )
  }
})
