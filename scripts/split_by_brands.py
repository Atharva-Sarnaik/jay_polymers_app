import csv
import re
import os

INPUT_CSV = r"c:\Users\Atharva Sarnaik\Desktop\POLYMERS APP\data\jay_polymers_full_catalog.csv"
OUTPUT_DIR = r"c:\Users\Atharva Sarnaik\Desktop\POLYMERS APP\data\brand_catalogs"

def extract_brand(name):
    name_lower = name.lower()
    brands = ['angila', 'tata', 'ambika', 'kothari', 'kisan', 'vectus', 'prayag', 'plasto', 'ashirvad', 'astral', 'supreme', 'finolex', 'prince', 'jay']
    for b in brands:
        if b in name_lower:
            return b.capitalize()
    
    if 'ptmt' in name_lower:
        return 'PTMT'
        
    if 'rrj coupler' in name_lower or 'rrj rubber ring' in name_lower:
        return 'Kothari'
        
    if 'gloria' in name_lower or 'venus' in name_lower:
        return 'Venus'
        
    if 'vecuts' in name_lower or 'vectu ' in name_lower:
        return 'Vectus'
        
    if 'fino ' in name_lower:
        return 'Finolex'
        
    if 'suprem' in name_lower:
        return 'Supreme'
        
    return 'Generic'

def extract_series(name, brand):
    name_lower = name.lower()
    
    if brand in ['Vectus', 'PTMT', 'Prayag']:
        series_list = ['chic', 'pro', 'royal', 'standard', 'silk', 'smart', 'hush', 'centra', 'swift']
        for s in series_list:
            if s in name_lower or f"({s})" in name_lower:
                return s.capitalize()
                
    if brand == 'Kisan' or brand == 'Generic':
        if 'cpvc' in name_lower: return 'CPVC Fittings'
        if 'upvc' in name_lower: return 'UPVC Fittings'
        if 'pvc' in name_lower: return 'PVC Fittings'
        if 'hdpe' in name_lower: return 'HDPE Pipes'
        if 'agri' in name_lower: return 'Agriculture'
        if 'swr' in name_lower: return 'SWR Pipes & Fittings'
        
    return 'General'

def extract_size(name):
    # Try to find sizes like 1/2", 3/4", 1", 15mm, 20mm, 15x20mm
    match = re.search(r'(\d+(?:/\d+)?\s*(?:"|inch|mm|cm|mtr|kg))', name, re.IGNORECASE)
    if match:
        return match.group(1)
    return ""

def main():
    if not os.path.exists(OUTPUT_DIR):
        os.makedirs(OUTPUT_DIR)
        
    # Read all items
    items = []
    with open(INPUT_CSV, 'r', encoding='utf-8') as f:
        reader = csv.DictReader(f)
        for row in reader:
            items.append(row['variant_name'])
            
    # Group by brand
    brands_data = {}
    
    for item in items:
        brand = extract_brand(item)
        series = extract_series(item, brand)
        size = extract_size(item)
        
        # Clean product name by trying to remove the brand if it's there
        product_name = item
        if brand.lower() in product_name.lower():
            product_name = re.sub(brand, '', product_name, flags=re.IGNORECASE).strip()
            
        if brand not in brands_data:
            brands_data[brand] = []
            
        brands_data[brand].append({
            'series': series,
            'product_name': product_name,
            'mrp': 0,
            'size': size,
            'original_name': item
        })
        
    # Write separate CSVs
    for brand, rows in brands_data.items():
        # Sort by series, then by product name
        rows.sort(key=lambda x: (x['series'], x['product_name']))
        
        filename = os.path.join(OUTPUT_DIR, f"{brand}_catalog.csv")
        with open(filename, 'w', newline='', encoding='utf-8') as f:
            # We match the format of product_catalog_vectus.csv: series,product_name,mrp,size,original_name
            writer = csv.DictWriter(f, fieldnames=['series', 'product_name', 'mrp', 'size', 'original_name'])
            writer.writeheader()
            writer.writerows(rows)
            
    print(f"Successfully split catalog into {len(brands_data)} brand CSVs in {OUTPUT_DIR}")

if __name__ == "__main__":
    main()
