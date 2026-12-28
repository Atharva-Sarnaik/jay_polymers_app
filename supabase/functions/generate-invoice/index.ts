// ─────────────────────────────────────────────────────────────
// generate-invoice/index.ts — Supabase Edge Function
// Generates a full GST invoice PDF with CGST/SGST or IGST split
// ─────────────────────────────────────────────────────────────
import { serve } from 'https://deno.land/std@0.177.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { PDFDocument, rgb, StandardFonts, PDFPage } from 'https://esm.sh/pdf-lib@1.17.1'

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}

// ── Fallback Seller details (overridden by app_settings table) ──
const ENV_SELLER_NAME    = Deno.env.get('SELLER_NAME')    ?? 'Jay Polymers'
const ENV_SELLER_GSTIN   = Deno.env.get('SELLER_GSTIN')   ?? 'GSTIN_PENDING'
const ENV_SELLER_ADDRESS = Deno.env.get('SELLER_ADDRESS') ?? 'Address Pending'
const ENV_GST_RATE       = Number(Deno.env.get('GST_RATE') ?? '18')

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

    const { order_id, issuer_mode, config_version } = await req.json()
    if (!order_id) throw new Error('order_id is required')

    // ── B06: Require explicitly configured and authorized standalone issuer ──
    if (issuer_mode !== 'standalone') {
      return new Response(
        JSON.stringify({
          error: 'Explicit issuer_mode="standalone" is required for Edge Function invoicing.',
        }),
        { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 409 }
      )
    }

    const { data: tallyRows, error: tallyCfgErr } = await supabase
      .from('tally_config')
      .select('id, is_enabled, issuer_mode, standalone_authorized_by, config_version')
      .limit(2)

    if (tallyCfgErr) throw tallyCfgErr
    if (!tallyRows || tallyRows.length !== 1) {
      return new Response(
        JSON.stringify({ error: 'Tally configuration is missing or ambiguous; cannot verify issuer.' }),
        { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 409 }
      )
    }

    const tallyCfg = tallyRows[0]
    if (
      tallyCfg.issuer_mode !== 'STANDALONE' ||
      tallyCfg.is_enabled !== false ||
      !tallyCfg.standalone_authorized_by
    ) {
      return new Response(
        JSON.stringify({ error: 'Standalone invoicing is not explicitly authorized.' }),
        { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 409 }
      )
    }

    if (config_version === undefined || config_version === null || Number(config_version) !== Number(tallyCfg.config_version)) {
      return new Response(
        JSON.stringify({ error: 'Configuration version is missing or stale; refresh and retry.' }),
        { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 409 }
      )
    }

    // ── F03: Require exactly one valid business settings row ──
    const { data: settingsRows, error: settingsErr } = await supabase
      .from('app_settings')
      .select('company_name, seller_gstin, seller_address, default_gst_rate_pct, round_off_enabled, invoice_terms, require_chit_before_invoice')
      .limit(2)

    if (settingsErr || !settingsRows || settingsRows.length !== 1) {
      return new Response(
        JSON.stringify({ error: 'Business settings are missing or ambiguous.' }),
        { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 409 }
      )
    }
    const appSettings = settingsRows[0]

    const SELLER_NAME = (appSettings.company_name as string | undefined)?.trim() || ENV_SELLER_NAME
    const SELLER_GSTIN = (appSettings.seller_gstin as string | undefined)?.trim() || ENV_SELLER_GSTIN
    const SELLER_ADDRESS = (appSettings.seller_address as string | undefined)?.trim() || ENV_SELLER_ADDRESS
    const DEFAULT_GST_RATE = Number(appSettings.default_gst_rate_pct ?? ENV_GST_RATE)
    const ROUND_OFF_ENABLED = Boolean(appSettings.round_off_enabled ?? true)
    const REQUIRE_CHIT = Boolean(appSettings.require_chit_before_invoice ?? true)
    const INVOICE_TERMS = (appSettings.invoice_terms as string | undefined)?.trim() || 'E. & O.E.'

    if (!SELLER_NAME || SELLER_GSTIN === 'GSTIN_PENDING') {
      return new Response(
        JSON.stringify({ error: 'Seller GSTIN and company profile must be configured before invoicing.' }),
        { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 400 }
      )
    }

    // Fetch full order (including status & tally_sync_status for transition guard)
    const { data: order, error: orderErr } = await supabase
      .from('orders')
      .select(`
        id, status, tally_sync_status, created_at, order_discount_pct, invoice_number,
        payable_paise, taxable_paise, total_tax_paise, cgst_paise, sgst_paise, igst_paise, round_off_paise, tax_regime,
        customers(name, phone, address, gstin, state_code),
        order_line_items(
          id, qty, mrp_snapshot, std_discount_rate_snapshot, additional_discount_rate,
          gst_rate_pct_snapshot, hsn_code_snapshot, variant_name_snapshot, brand_name_snapshot, series_name_snapshot,
          variants(name, hsn_code, gst_rate_pct, series(name, brands(name)))
        )
      `)
      .eq('id', order_id)
      .single()

    if (orderErr) throw orderErr
    if (!order) throw new Error('Order not found')

    const status = order.status as string
    if (
      status === 'INVOICED' ||
      status === 'SENT_TO_CUSTOMER' ||
      order.tally_sync_status === 'POSTED' ||
      order.tally_sync_status === 'UNCERTAIN' ||
      order.tally_sync_status === 'RESERVING'
    ) {
      return new Response(
        JSON.stringify({ error: `Order cannot be invoiced in state ${status} / ${order.tally_sync_status}.` }),
        { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 409 }
      )
    }
    if (status === 'DRAFT') {
      return new Response(
        JSON.stringify({ error: 'Cannot invoice a DRAFT order.' }),
        { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 409 }
      )
    }
    if (REQUIRE_CHIT && status === 'SUBMITTED') {
      return new Response(
        JSON.stringify({ error: 'Warehouse chit is required before invoicing.' }),
        { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 409 }
      )
    }

    const lineItems = (order.order_line_items as Array<Record<string, unknown>>) ?? []
    if (lineItems.length === 0) {
      return new Response(
        JSON.stringify({ error: 'Cannot generate invoice for an empty order.' }),
        { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 400 }
      )
    }

    // ── Atomic server-side standalone reservation before invoice number & PDF ──
    const { data: reservation, error: resErr } = await supabase.rpc(
      'reserve_standalone_invoice_issuance',
      {
        p_order_id: order_id,
        p_expected_config_version: Number(config_version),
        p_operator_id: user.id,
      }
    )
    if (resErr || !reservation?.reserved) {
      return new Response(
        JSON.stringify({ error: resErr?.message ?? 'Could not reserve standalone invoice issuance.' }),
        { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 409 }
      )
    }

    const attemptId = reservation.attempt_id as string
    const invoiceNumber = reservation.invoice_number as string

    try {

    // ── Price computation ──────────────────────────────────────
    type LineComputed = {
      id: string; variantName: string; brandName: string; seriesName: string
      hsnCode: string; qty: number; mrp: number; gstRate: number
      stdDisc: number; addlDisc: number; unitPrice: number; lineTotal: number
    }

    let subtotal = 0
    const computed: LineComputed[] = lineItems.map((item) => {
      const variant = item.variants as Record<string, unknown>
      const series = variant.series as Record<string, unknown>
      const brand = series.brands as Record<string, string>

      const mrp = Number(item.mrp_snapshot ?? 0)
      const stdDisc = Number(item.std_discount_rate_snapshot ?? 0)
      const addlDisc = Number(item.additional_discount_rate ?? 0)
      const gstRate = Number(item.gst_rate_pct_snapshot ?? variant.gst_rate_pct ?? DEFAULT_GST_RATE)
      const qty = Number(item.qty ?? 0)
      const unitPrice = mrp * (1 - stdDisc / 100) * (1 - addlDisc / 100)
      const lineTotal = unitPrice * qty
      subtotal += lineTotal

      return {
        id: item.id as string,
        variantName: (item.variant_name_snapshot as string | null) ?? (variant.name as string),
        brandName: (item.brand_name_snapshot as string | null) ?? brand.name,
        seriesName: (item.series_name_snapshot as string | null) ?? (series.name as string),
        hsnCode: (item.hsn_code_snapshot as string | null) ?? (variant.hsn_code as string) ?? '',
        qty, mrp, gstRate, stdDisc, addlDisc, unitPrice, lineTotal
      }
    })

    const customer = order.customers as Record<string, string>
    const orderDiscPct = (order.order_discount_pct as number) ?? 0
    if (order.tax_regime === 'AMBIGUOUS') {
      return new Response(
        JSON.stringify({ error: 'Supply state / tax regime is AMBIGUOUS; resolve before invoicing.' }),
        { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 409 }
      )
    }

    const hasStoredTotals =
      order.payable_paise !== null && order.payable_paise !== undefined &&
      order.taxable_paise !== null && order.taxable_paise !== undefined &&
      order.total_tax_paise !== null && order.total_tax_paise !== undefined

    // Determine intra-state (CGST+SGST) vs inter-state (IGST), preferring immutable order.tax_regime
    const sellerState = /^\d{2}/.test(SELLER_GSTIN) ? SELLER_GSTIN.substring(0, 2) : null
    const buyerGstin = customer.gstin ?? ''
    const buyerState = /^\d{2}/.test(buyerGstin)
      ? buyerGstin.substring(0, 2)
      : (customer.state_code && /^\d{2}$/.test(customer.state_code) ? customer.state_code : null)
    const isInterState = order.tax_regime
      ? order.tax_regime === 'INTERSTATE'
      : Boolean(sellerState && buyerState && sellerState !== buyerState)

    const afterOrderDisc = hasStoredTotals
      ? Number(order.taxable_paise) / 100
      : subtotal * (1 - orderDiscPct / 100)
    const totalTax = hasStoredTotals
      ? Number(order.total_tax_paise) / 100
      : computed.reduce(
          (sum, c) => sum + (c.lineTotal * (1 - orderDiscPct / 100)) * (c.gstRate / 100),
          0
        )
    const cgst = hasStoredTotals
      ? (isInterState ? 0 : Number(order.cgst_paise ?? 0) / 100)
      : (isInterState ? 0 : totalTax / 2)
    const sgst = hasStoredTotals
      ? (isInterState ? 0 : Number(order.sgst_paise ?? 0) / 100)
      : (isInterState ? 0 : totalTax / 2)
    const igst = hasStoredTotals
      ? (isInterState ? Number(order.igst_paise ?? 0) / 100 : 0)
      : (isInterState ? totalTax : 0)
    const rawGrand = afterOrderDisc + totalTax
    const grandTotal = hasStoredTotals
      ? Number(order.payable_paise) / 100
      : (ROUND_OFF_ENABLED ? Math.round(rawGrand) : rawGrand)
    const effectiveGstLabel = computed.length > 0 && computed.every((c) => c.gstRate === computed[0].gstRate)
      ? `${computed[0].gstRate}%`
      : 'Slabs'

    // ── Build PDF ──────────────────────────────────────────────
    const pdfDoc = await PDFDocument.create()
    let page: PDFPage = pdfDoc.addPage([595, 842])
    const font = await pdfDoc.embedFont(StandardFonts.Helvetica)
    const bold = await pdfDoc.embedFont(StandardFonts.HelveticaBold)
    const { width, height } = page.getSize()
    const margin = 40
    let y = height - margin

    const cols = [
      { label: '#',          x: margin + 2   },
      { label: 'Item',       x: margin + 18  },
      { label: 'HSN',        x: margin + 200 },
      { label: 'Qty',        x: margin + 255 },
      { label: 'MRP',        x: margin + 290 },
      { label: 'Unit Price', x: margin + 340 },
      { label: 'Total',      x: margin + 430 },
    ]

    const drawTableHeader = (targetPage: PDFPage, curY: number): number => {
      targetPage.drawRectangle({ x: margin, y: curY - 4, width: width - margin * 2, height: 22, color: rgb(0.05, 0.11, 0.17) })
      for (const col of cols) {
        targetPage.drawText(col.label, { x: col.x, y: curY + 2, font: bold, size: 8.5, color: rgb(1, 1, 1) })
      }
      return curY - 26
    }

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
    page.drawText(customer.name ?? '', { x: 320, y, font: bold, size: 11, color: rgb(0.1, 0.2, 0.3) })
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
    y = drawTableHeader(page, y)

    for (let i = 0; i < computed.length; i++) {
      if (y < 90) {
        page = pdfDoc.addPage([595, 842])
        y = page.getSize().height - margin
        y = drawTableHeader(page, y)
      }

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

    // Ensure totals & footer fit on current page
    if (y < 160) {
      page = pdfDoc.addPage([595, 842])
      y = page.getSize().height - margin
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
    const halfSlabLabel = computed.length > 0 && computed.every((c) => c.gstRate === computed[0].gstRate)
      ? `${computed[0].gstRate / 2}%`
      : 'Slabs'
    if (isInterState) {
      drawTotal(`IGST (${effectiveGstLabel})`, `Rs. ${igst.toFixed(2)}`)
    } else {
      drawTotal(`CGST (${halfSlabLabel})`, `Rs. ${cgst.toFixed(2)}`)
      drawTotal(`SGST (${halfSlabLabel})`, `Rs. ${sgst.toFixed(2)}`)
    }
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
    page.drawText(`${INVOICE_TERMS.substring(0, 75)} — ${SELLER_NAME}`, {
      x: margin, y, font, size: 8, color: rgb(0.6, 0.6, 0.6)
    })

    const pdfBytes = await pdfDoc.save()

      // ── Upload to Storage & finalize atomically ──
      const fileName = `invoices/${order_id}_standalone_${attemptId}_${Date.now()}.pdf`
      const { error: uploadErr } = await supabase.storage
        .from('invoices')
        .upload(fileName, pdfBytes, { contentType: 'application/pdf', upsert: true })
      if (uploadErr) throw uploadErr

      const { data: signedData, error: signedErr } = await supabase.storage
        .from('invoices')
        .createSignedUrl(fileName, 300)
      if (signedErr) throw signedErr

      const lineTotals = computed.map((c) => {
        const effUnit = c.unitPrice * (1 - orderDiscPct / 100)
        return {
          id: c.id,
          effective_unit_price: Number(effUnit.toFixed(4)),
          line_total: Number((effUnit * c.qty).toFixed(2)),
        }
      })

      const { error: finErr } = await supabase.rpc('finalize_standalone_invoice', {
        p_order_id: order_id,
        p_attempt_id: attemptId,
        p_invoice_pdf_url: fileName,
        p_line_totals: lineTotals,
        p_operator_id: user.id,
      })
      if (finErr) throw finErr

      return new Response(
        JSON.stringify({ invoice_url: signedData.signedUrl, storage_path: fileName, invoice_number: invoiceNumber }),
        { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 200 }
      )
    } catch (postResErr) {
      await supabase.rpc('release_standalone_invoice_reservation', {
        p_order_id: order_id,
        p_attempt_id: attemptId,
        p_operator_id: user.id,
      })
      throw postResErr
    }
  } catch (err) {
    console.error(err)
    return new Response(
      JSON.stringify({ error: (err as Error).message }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 500 }
    )
  }
})
