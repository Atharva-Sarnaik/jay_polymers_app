// ─────────────────────────────────────────────────────────────
// generate-invoice/index.ts — Supabase Edge Function
// Generates a full GST invoice PDF with CGST/SGST split
// ─────────────────────────────────────────────────────────────
import { serve } from 'https://deno.land/std@0.177.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { PDFDocument, rgb, StandardFonts } from 'https://esm.sh/pdf-lib@1.17.1'

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}

// ── Seller details (set as Supabase secrets or env vars) ──────
const SELLER_NAME    = Deno.env.get('SELLER_NAME')    ?? 'Jay Polymers'
const SELLER_GSTIN   = Deno.env.get('SELLER_GSTIN')   ?? 'GSTIN_PENDING'
const SELLER_ADDRESS = Deno.env.get('SELLER_ADDRESS')  ?? 'Address Pending'
const GST_RATE       = 18 // 9% CGST + 9% SGST (intra-state)

serve(async (req: Request) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })

  try {
    const { order_id } = await req.json()
    if (!order_id) throw new Error('order_id is required')

    const supabase = createClient(
      Deno.env.get('SUPABASE_URL')!,
      Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
    )

    // Fetch full order
    const { data: order, error: orderErr } = await supabase
      .from('orders')
      .select(`
        id, created_at, order_discount_pct,
        customers(name, phone, address, gstin),
        order_line_items(
          id, qty, mrp_snapshot, std_discount_rate_snapshot, additional_discount_rate,
          variants(name, hsn_code, series(name, brands(name)))
        )
      `)
      .eq('id', order_id)
      .single()

    if (orderErr) throw orderErr

    // Generate invoice number
    const { data: invNumData } = await supabase.rpc('generate_invoice_number')
    const invoiceNumber = invNumData as string ?? `JP-INV-${Date.now()}`

    // ── Price computation ──────────────────────────────────────
    const lineItems = order.order_line_items as Array<Record<string, unknown>>
    type LineComputed = {
      variantName: string; brandName: string; seriesName: string
      hsnCode: string; qty: number; mrp: number
      stdDisc: number; addlDisc: number; unitPrice: number; lineTotal: number
    }

    let subtotal = 0
    const computed: LineComputed[] = lineItems.map((item) => {
      const variant = item.variants as Record<string, unknown>
      const series = variant.series as Record<string, unknown>
      const brand = series.brands as Record<string, string>

      const mrp = item.mrp_snapshot as number
      const stdDisc = item.std_discount_rate_snapshot as number
      const addlDisc = item.additional_discount_rate as number ?? 0
      const qty = item.qty as number
      const unitPrice = mrp * (1 - stdDisc / 100) * (1 - addlDisc / 100)
      const lineTotal = unitPrice * qty
      subtotal += lineTotal

      return {
        variantName: variant.name as string,
        brandName: brand.name,
        seriesName: series.name as string,
        hsnCode: (variant.hsn_code as string) ?? '',
        qty, mrp, stdDisc, addlDisc, unitPrice, lineTotal
      }
    })

    const orderDiscPct = (order.order_discount_pct as number) ?? 0
    const afterOrderDisc = subtotal * (1 - orderDiscPct / 100)
    const cgst = afterOrderDisc * 0.09
    const sgst = afterOrderDisc * 0.09
    const grandTotal = afterOrderDisc + cgst + sgst

    // ── Build PDF ──────────────────────────────────────────────
    const pdfDoc = await PDFDocument.create()
    const page = pdfDoc.addPage([595, 842])
    const font = await pdfDoc.embedFont(StandardFonts.Helvetica)
    const bold = await pdfDoc.embedFont(StandardFonts.HelveticaBold)
    const { width, height } = page.getSize()
    const margin = 40
    let y = height - margin

    // ── Header ────────────────────────────────────────────────
    page.drawRectangle({ x: 0, y: height - 80, width, height: 80, color: rgb(0.05, 0.11, 0.17) })
    page.drawText('TAX INVOICE', { x: margin, y: height - 30, font: bold, size: 16, color: rgb(0.91, 0.63, 0.12) })
    page.drawText(SELLER_NAME, { x: margin, y: height - 50, font: bold, size: 14, color: rgb(1, 1, 1) })
    page.drawText(`GSTIN: ${SELLER_GSTIN}`, { x: margin, y: height - 66, font, size: 9, color: rgb(0.7, 0.8, 0.9) })
    page.drawText(invoiceNumber, { x: 400, y: height - 30, font: bold, size: 12, color: rgb(1, 1, 1) })
    const invDate = new Date().toLocaleDateString('en-IN', { day: '2-digit', month: 'short', year: 'numeric' })
    page.drawText(`Date: ${invDate}`, { x: 400, y: height - 46, font, size: 10, color: rgb(0.8, 0.8, 0.8) })
    y = height - 100

    // ── Seller / Buyer addresses ──────────────────────────────
    page.drawText('SELLER', { x: margin, y, font: bold, size: 9, color: rgb(0.4, 0.5, 0.6) })
    page.drawText('BUYER', { x: 320, y, font: bold, size: 9, color: rgb(0.4, 0.5, 0.6) })
    y -= 14
    page.drawText(SELLER_NAME, { x: margin, y, font: bold, size: 11, color: rgb(0.1, 0.2, 0.3) })
    const customer = order.customers as Record<string, string>
    page.drawText(customer.name, { x: 320, y, font: bold, size: 11, color: rgb(0.1, 0.2, 0.3) })
    y -= 12
    page.drawText(SELLER_ADDRESS, { x: margin, y, font, size: 9, color: rgb(0.4, 0.5, 0.6) })
    if (customer.address) page.drawText(customer.address, { x: 320, y, font, size: 9, color: rgb(0.4, 0.5, 0.6) })
    y -= 12
    if (customer.gstin) {
      page.drawText(`GSTIN: ${customer.gstin}`, { x: 320, y, font, size: 9, color: rgb(0.4, 0.5, 0.6) })
      y -= 12
    }
    y -= 16

    // ── Line items table ──────────────────────────────────────
    page.drawRectangle({ x: margin, y: y - 4, width: width - margin * 2, height: 22, color: rgb(0.05, 0.11, 0.17) })
    const cols = [
      { label: '#',       x: margin + 2   },
      { label: 'Item',    x: margin + 18  },
      { label: 'HSN',     x: margin + 200 },
      { label: 'Qty',     x: margin + 255 },
      { label: 'MRP',     x: margin + 290 },
      { label: 'Unit Price', x: margin + 340 },
      { label: 'Total',   x: margin + 430 },
    ]
    for (const col of cols) {
      page.drawText(col.label, { x: col.x, y: y + 2, font: bold, size: 8.5, color: rgb(1, 1, 1) })
    }
    y -= 26

    for (let i = 0; i < computed.length; i++) {
      const c = computed[i]
      const even = i % 2 === 0
      if (even) page.drawRectangle({ x: margin, y: y - 4, width: width - margin * 2, height: 20, color: rgb(0.96, 0.97, 0.99) })
      page.drawText(`${i + 1}`, { x: margin + 2, y, font, size: 8.5, color: rgb(0.3, 0.4, 0.5) })
      page.drawText(`${c.brandName} ${c.variantName}`.substring(0, 28), { x: margin + 18, y, font, size: 8.5, color: rgb(0.1, 0.2, 0.3) })
      page.drawText(c.hsnCode, { x: margin + 200, y, font, size: 8, color: rgb(0.4, 0.5, 0.6) })
      page.drawText(`${c.qty}`, { x: margin + 255, y, font, size: 8.5, color: rgb(0.2, 0.3, 0.4) })
      page.drawText(`Rs. ${c.mrp.toFixed(2)}`, { x: margin + 290, y, font, size: 8.5, color: rgb(0.4, 0.5, 0.6) })
      page.drawText(`Rs. ${c.unitPrice.toFixed(2)}`, { x: margin + 340, y, font, size: 8.5, color: rgb(0.2, 0.3, 0.4) })
      page.drawText(`Rs. ${c.lineTotal.toFixed(2)}`, { x: margin + 430, y, font: bold, size: 9, color: rgb(0.1, 0.2, 0.3) })
      y -= 22
    }

    y -= 10
    page.drawLine({ start: { x: margin, y }, end: { x: width - margin, y }, thickness: 1, color: rgb(0.7, 0.8, 0.9) })
    y -= 16

    // ── Totals ────────────────────────────────────────────────
    const totalsX = 350
    const drawTotal = (label: string, value: string, isBold = false) => {
      page.drawText(label, { x: totalsX, y, font: isBold ? bold : font, size: isBold ? 10 : 9, color: rgb(0.2, 0.3, 0.4) })
      page.drawText(value, { x: 460, y, font: isBold ? bold : font, size: isBold ? 10 : 9, color: isBold ? rgb(0.91, 0.63, 0.12) : rgb(0.2, 0.3, 0.4) })
      y -= 14
    }
    drawTotal('Subtotal', `Rs. ${subtotal.toFixed(2)}`)
    if (orderDiscPct > 0) drawTotal(`Order Disc (${orderDiscPct}%)`, `- Rs. ${(subtotal * orderDiscPct / 100).toFixed(2)}`)
    drawTotal('Taxable Value', `Rs. ${afterOrderDisc.toFixed(2)}`)
    drawTotal('CGST @9%', `Rs. ${cgst.toFixed(2)}`)
    drawTotal('SGST @9%', `Rs. ${sgst.toFixed(2)}`)
    y -= 4
    page.drawLine({ start: { x: totalsX, y }, end: { x: width - margin, y }, thickness: 0.5, color: rgb(0.91, 0.63, 0.12) })
    y -= 14
    drawTotal('GRAND TOTAL', `Rs. ${grandTotal.toFixed(2)}`, true)

    // ── Footer ────────────────────────────────────────────────
    y -= 20
    page.drawText('This is a computer-generated invoice and does not require a signature.', {
      x: margin, y, font, size: 8, color: rgb(0.6, 0.6, 0.6)
    })
    y -= 12
    page.drawText(`E. & O.E. — ${SELLER_NAME} — Thank you for your business!`, {
      x: margin, y, font, size: 8, color: rgb(0.6, 0.6, 0.6)
    })

    const pdfBytes = await pdfDoc.save()

    // ── Upload to Storage ──────────────────────────────────────
    const fileName = `invoices/${order_id}_invoice_${Date.now()}.pdf`
    await supabase.storage.from('invoices').upload(fileName, pdfBytes, { contentType: 'application/pdf', upsert: true })

    const { data: signedData } = await supabase.storage.from('invoices').createSignedUrl(fileName, 86400)

    // ── Update line items with computed prices ────────────────
    for (let i = 0; i < lineItems.length; i++) {
      const item = lineItems[i]
      const c = computed[i]
      await supabase.from('order_line_items').update({
        effective_unit_price: c.unitPrice,
        line_total: c.lineTotal,
      }).eq('id', item.id as string)
    }

    // ── Update order status ────────────────────────────────────
    await supabase.from('orders').update({
      status: 'INVOICED',
      invoice_pdf_url: signedData!.signedUrl,
      invoice_number: invoiceNumber,
      invoiced_at: new Date().toISOString(),
    }).eq('id', order_id)

    return new Response(
      JSON.stringify({ invoice_url: signedData!.signedUrl, invoice_number: invoiceNumber }),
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
