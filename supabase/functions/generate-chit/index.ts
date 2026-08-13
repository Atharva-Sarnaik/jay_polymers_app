// ─────────────────────────────────────────────────────────────
// generate-chit/index.ts — Supabase Edge Function
// Generates a warehouse chit PDF (NO pricing) and uploads to Storage
// ─────────────────────────────────────────────────────────────
import { serve } from 'https://deno.land/std@0.177.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { PDFDocument, rgb, StandardFonts } from 'https://esm.sh/pdf-lib@1.17.1'

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}

serve(async (req: Request) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })

  try {
    const { order_id } = await req.json()
    if (!order_id) throw new Error('order_id is required')

    // Use service role to bypass RLS
    const supabase = createClient(
      Deno.env.get('SUPABASE_URL')!,
      Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
    )

    // Fetch order + line items with brand/series/variant names
    const { data: order, error: orderErr } = await supabase
      .from('orders')
      .select(`
        id,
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

    // ── Build PDF ──────────────────────────────────────────────
    const pdfDoc = await PDFDocument.create()
    const page = pdfDoc.addPage([595, 842]) // A4
    const font = await pdfDoc.embedFont(StandardFonts.Helvetica)
    const boldFont = await pdfDoc.embedFont(StandardFonts.HelveticaBold)
    const { width, height } = page.getSize()

    const margin = 40
    let y = height - margin

    // Header
    page.drawText('JAY POLYMERS', { x: margin, y, font: boldFont, size: 20, color: rgb(0.05, 0.11, 0.17) })
    y -= 20
    page.drawText('WAREHOUSE CHIT', { x: margin, y, font: boldFont, size: 14, color: rgb(0.91, 0.63, 0.12) })
    y -= 16
    page.drawLine({ start: { x: margin, y }, end: { x: width - margin, y }, thickness: 1.5, color: rgb(0.91, 0.63, 0.12) })
    y -= 20

    // Order info
    const customer = order.customers as Record<string, string>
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
    page.drawRectangle({ x: margin, y: y - 4, width: width - margin * 2, height: 22, color: rgb(0.05, 0.11, 0.17) })
    page.drawText('#', { x: margin + 4, y: y + 2, font: boldFont, size: 9, color: rgb(1, 1, 1) })
    page.drawText('Brand', { x: margin + 22, y: y + 2, font: boldFont, size: 9, color: rgb(1, 1, 1) })
    page.drawText('Series', { x: margin + 95, y: y + 2, font: boldFont, size: 9, color: rgb(1, 1, 1) })
    page.drawText('Variant Description', { x: margin + 225, y: y + 2, font: boldFont, size: 9, color: rgb(1, 1, 1) })
    page.drawText('Std Pkg', { x: margin + 425, y: y + 2, font: boldFont, size: 9, color: rgb(1, 1, 1) })
    page.drawText('Qty', { x: margin + 475, y: y + 2, font: boldFont, size: 9, color: rgb(1, 1, 1) })
    y -= 26

    // Helper to wrap text into array of lines based on max width
    const wrapText = (text: string, maxWidth: number, fontObj: any, fontSize: number): string[] => {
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

      const isEven = rowNum % 2 === 0
      if (isEven) {
        page.drawRectangle({ x: margin, y: y - rowHeight + 16, width: width - margin * 2, height: rowHeight, color: rgb(0.96, 0.97, 0.99) })
      }

      page.drawText(`${rowNum}`, { x: margin + 4, y, font, size: 8.5, color: rgb(0.2, 0.3, 0.4) })
      page.drawText(brand.name ?? '', { x: margin + 22, y, font, size: 8.5, color: rgb(0.2, 0.3, 0.4) })

      // Draw series lines
      let curY = y
      for (const line of seriesLines) {
        page.drawText(line, { x: margin + 95, y: curY, font, size: 8.5, color: rgb(0.2, 0.3, 0.4) })
        curY -= 11
      }

      // Draw variant lines
      curY = y
      for (const line of variantLines) {
        page.drawText(line, { x: margin + 225, y: curY, font: boldFont, size: 8.5, color: rgb(0.1, 0.2, 0.3) })
        curY -= 11
      }

      page.drawText(`${variant.std_pkg_qty ?? 1}`, { x: margin + 425, y, font, size: 8.5, color: rgb(0.4, 0.5, 0.6) })
      page.drawText(`${item.qty}`, { x: margin + 475, y, font: boldFont, size: 10.5, color: rgb(0.05, 0.11, 0.17) })

      y -= rowHeight + 4
      rowNum++

      // New page if needed
      if (y < 80) {
        const newPage = pdfDoc.addPage([595, 842])
        y = newPage.getSize().height - margin
      }
    }

    y -= 20
    page.drawLine({ start: { x: margin, y }, end: { x: width - margin, y }, thickness: 0.5, color: rgb(0.7, 0.8, 0.9) })
    y -= 14
    page.drawText('* This chit is for warehouse use only. No pricing information.', {
      x: margin, y, font, size: 9, color: rgb(0.6, 0.6, 0.6)
    })
    y -= 12
    page.drawText('Authorised by Accountant — Jay Polymers', { x: margin, y, font, size: 9, color: rgb(0.6, 0.6, 0.6) })

    const pdfBytes = await pdfDoc.save()

    // ── Upload to Storage ──────────────────────────────────────
    const fileName = `chits/${order_id}_chit_${Date.now()}.pdf`
    const { error: uploadErr } = await supabase.storage
      .from('chits')
      .upload(fileName, pdfBytes, { contentType: 'application/pdf', upsert: true })
    if (uploadErr) throw uploadErr

    // Get signed URL (24h validity)
    const { data: signedData, error: signedErr } = await supabase.storage
      .from('chits')
      .createSignedUrl(fileName, 86400)
    if (signedErr) throw signedErr

    // ── Update order status ────────────────────────────────────
    await supabase.from('orders').update({
      status: 'CHIT_GENERATED',
      chit_pdf_url: signedData.signedUrl,
      chit_generated_at: new Date().toISOString(),
    }).eq('id', order_id)

    return new Response(
      JSON.stringify({ chit_url: signedData.signedUrl }),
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

function _truncate(str: string, maxLen: number): string {
  return str.length > maxLen ? str.substring(0, maxLen - 1) + '…' : str
}
