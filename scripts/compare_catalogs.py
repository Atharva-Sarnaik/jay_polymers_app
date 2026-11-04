import csv
import os
import re

DATA_DIR = r"c:\Users\Atharva Sarnaik\Desktop\POLYMERS APP\data"
MASTER_MD = r"c:\Users\Atharva Sarnaik\Desktop\POLYMERS APP\jay_polymers_app\Master.md"
OUTPUT_FILE = r"c:\Users\Atharva Sarnaik\Desktop\POLYMERS APP\missing_kisan_vectus.txt"

def normalize(name):
    name = re.sub(r'\s+', ' ', str(name).strip()).lower()
    return name

def load_catalog_items():
    catalog_tokens = set()
    catalog_full_names = set()
    
    for filename in os.listdir(DATA_DIR):
        if filename.endswith(".csv"):
            filepath = os.path.join(DATA_DIR, filename)
            try:
                with open(filepath, 'r', encoding='utf-8', errors='ignore') as f:
                    reader = csv.DictReader(f)
                    for row in reader:
                        for val in row.values():
                            if val:
                                n_val = normalize(val)
                                catalog_full_names.add(n_val)
                                for token in n_val.split():
                                    if len(token) > 2:
                                        catalog_tokens.add(token)
                                        
                        if 'Product Name' in row and 'Size' in row:
                            combined = normalize(f"{row['Product Name']} {row['Size']}")
                            catalog_full_names.add(combined)
            except Exception as e:
                print(f"Could not read {filename}: {e}")
                
    return catalog_full_names, catalog_tokens

def parse_master_md():
    items = []
    ignore_phrases = [
        "M/s JAY POLYMERS",
        "List of Stock Items",
        "Page ",
        "continued ...",
        "UDYAM :",
        "Contact :",
        "E-Mail :",
        "Tal : Shirol",
        "Plot No.84",
        "Jaysingpur.",
        "1-Apr-25 to"
    ]
    
    current_parents = {}
    
    with open(MASTER_MD, 'r', encoding='utf-8', errors='ignore') as f:
        for raw_line in f:
            if not raw_line.strip():
                continue
                
            skip = False
            for phrase in ignore_phrases:
                if phrase in raw_line:
                    skip = True
                    break
                    
            if raw_line.startswith('\x0c'):
                skip = True
                
            if not skip:
                leading_spaces = len(raw_line) - len(raw_line.lstrip())
                line_text = raw_line.strip()
                
                # Update hierarchy
                current_parents[leading_spaces] = line_text
                keys_to_delete = [k for k in current_parents if k > leading_spaces]
                for k in keys_to_delete:
                    del current_parents[k]
                    
                # Check if this item belongs to Kisan or Vectus hierarchy
                is_target = False
                for p_text in current_parents.values():
                    lower_text = p_text.lower()
                    if 'kisan' in lower_text or 'vectus' in lower_text:
                        is_target = True
                        break
                        
                if is_target:
                    items.append(line_text)
                
    return items

def is_matching(master_item, catalog_full_names, catalog_tokens):
    n_master = normalize(master_item)
    
    if n_master in catalog_full_names:
        return True
        
    for c_name in catalog_full_names:
        if n_master in c_name or c_name in n_master:
            if len(n_master) > 5 and len(c_name) > 5:
                return True
                
    m_tokens = [t for t in n_master.split() if len(t) > 2]
    if not m_tokens:
        return False
        
    matched_tokens = [t for t in m_tokens if t in catalog_tokens]
    if len(matched_tokens) == len(m_tokens) and len(m_tokens) >= 2:
        return True
        
    return False

def main():
    print("Loading catalog items...")
    catalog_full_names, catalog_tokens = load_catalog_items()
    
    print("Parsing Master.md for Kisan and Vectus items...")
    master_items = parse_master_md()
    print(f"Parsed {len(master_items)} Kisan/Vectus items from Master.md.")
    
    missing_items = []
    for item in master_items:
        # Ignore category headers that don't represent actual items
        if item.lower() in ['kisan', 'vectus']:
            continue
            
        if not is_matching(item, catalog_full_names, catalog_tokens):
            missing_items.append(item)
            
    print(f"Found {len(missing_items)} Kisan/Vectus items missing from catalogs.")
    
    with open(OUTPUT_FILE, 'w', encoding='utf-8') as f:
        f.write("Kisan & Vectus Items missing from uploaded Catalogs:\n")
        f.write("="*60 + "\n\n")
        for item in missing_items:
            f.write(f"{item}\n")
            
    print(f"Saved to {OUTPUT_FILE}")

if __name__ == "__main__":
    main()
