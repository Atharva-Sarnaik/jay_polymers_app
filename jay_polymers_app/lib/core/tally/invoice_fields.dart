String stateLine(String gst, String code) {
  final id = (RegExp(r'^\d{2}').firstMatch(gst.trim())?.group(0) ?? code.trim())
      .padLeft(2, '0');
  const names = [
    '',
    'Jammu and Kashmir',
    'Himachal Pradesh',
    'Punjab',
    'Chandigarh',
    'Uttarakhand',
    'Haryana',
    'Delhi',
    'Rajasthan',
    'Uttar Pradesh',
    'Bihar',
    'Sikkim',
    'Arunachal Pradesh',
    'Nagaland',
    'Manipur',
    'Mizoram',
    'Tripura',
    'Meghalaya',
    'Assam',
    'West Bengal',
    'Jharkhand',
    'Odisha',
    'Chhattisgarh',
    'Madhya Pradesh',
    'Gujarat',
    'Daman and Diu',
    'Dadra and Nagar Haveli and Daman and Diu',
    'Maharashtra',
    'Andhra Pradesh',
    'Karnataka',
    'Goa',
    'Lakshadweep',
    'Kerala',
    'Tamil Nadu',
    'Puducherry',
    'Andaman and Nicobar Islands',
    'Telangana',
    'Andhra Pradesh',
    'Ladakh',
  ];
  final i = int.tryParse(id) ?? 0;
  return id == '00'
      ? 'State: -'
      : 'State: ${i > 0 && i < names.length ? names[i] : code}  Code: $id';
}

int? balancePaise(String input) {
  if (!RegExp(r'^-?\d{1,11}(\.\d{1,2})?$').hasMatch(input)) return null;
  final parts = input.replaceFirst('-', '').split('.');
  return (input.startsWith('-') ? -1 : 1) *
      (100 * int.parse(parts.first) +
          (parts.length > 1 ? int.parse(parts.last.padRight(2, '0')) : 0));
}

String? paymentUri(String id, String holder, String number, int paise) {
  if (!RegExp(r'^[a-zA-Z0-9._-]+@[a-zA-Z0-9.-]+$').hasMatch(id) ||
      holder.trim().isEmpty ||
      paise <= 0)
    return null;
  final values = {
    'pa': id,
    'pn': holder,
    'am': '${paise ~/ 100}.${(paise % 100).toString().padLeft(2, '0')}',
    'cu': 'INR',
    'tn': 'Invoice $number',
  };
  return 'upi://pay?' +
      values.entries
          .map((e) => '${e.key}=${Uri.encodeComponent(e.value)}')
          .join('&');
}

String rupeeWords(int paise) {
  const small = [
    'Zero',
    'One',
    'Two',
    'Three',
    'Four',
    'Five',
    'Six',
    'Seven',
    'Eight',
    'Nine',
    'Ten',
    'Eleven',
    'Twelve',
    'Thirteen',
    'Fourteen',
    'Fifteen',
    'Sixteen',
    'Seventeen',
    'Eighteen',
    'Nineteen',
  ];
  const tens = [
    '',
    '',
    'Twenty',
    'Thirty',
    'Forty',
    'Fifty',
    'Sixty',
    'Seventy',
    'Eighty',
    'Ninety',
  ];
  String spell(int n) {
    if (n < 20) return small[n];
    if (n < 100)
      return tens[n ~/ 10] + (n % 10 == 0 ? '' : ' ' + small[n % 10]);
    final base = n >= 10000000
        ? 10000000
        : n >= 100000
        ? 100000
        : n >= 1000
        ? 1000
        : 100;
    const units = {
      100: 'Hundred',
      1000: 'Thousand',
      100000: 'Lakh',
      10000000: 'Crore',
    };
    return '${spell(n ~/ base)} ${units[base]}' +
        (n % base == 0 ? '' : ' ' + spell(n % base));
  }

  return 'Indian Rupees ${spell(paise ~/ 100)}' +
      (paise % 100 == 0 ? '' : ' and ${spell(paise % 100)} Paise') +
      ' Only';
}
