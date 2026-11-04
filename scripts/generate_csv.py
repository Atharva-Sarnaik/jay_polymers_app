import csv
import re

MASTER_MD = r"c:\Users\Atharva Sarnaik\Desktop\POLYMERS APP\jay_polymers_app\Master.md"
OUTPUT_CSV = r"c:\Users\Atharva Sarnaik\Desktop\POLYMERS APP\data\jay_polymers_full_catalog.csv"

def parse_master_md():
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
    
    lines = []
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
                text = raw_line.strip()
                lines.append((leading_spaces, text))
                
    return lines

def build_hierarchy(lines):
    items = []
    hierarchy = [] # list of (indent, name)
    
    for i, (indent, text) in enumerate(lines):
        # Update hierarchy stack
        hierarchy = [h for h in hierarchy if h[0] < indent]
        hierarchy.append((indent, text))
        
        # Check if it's a leaf node. 
        # A leaf node is either the last line, or the next line has <= indent.
        # However, sometimes items are listed at the same indent as their parents if it's malformed, 
        # but generally in Tally, an item has no children.
        is_leaf = False
        if i == len(lines) - 1:
            is_leaf = True
        else:
            next_indent = lines[i+1][0]
            if next_indent <= indent:
                is_leaf = True
                
        if is_leaf:
            names = [h[1] for h in hierarchy]
            items.append(names)
            
    return items

def main():
    print("Parsing Master.md...")
    lines = parse_master_md()
    
    print(f"Extracted {len(lines)} valid lines.")
    items = build_hierarchy(lines)
    
    print(f"Found {len(items)} leaf items.")
    
    # Write to CSV
    # The expected CSV format is: brand,series,variant_name,mrp,std_pkg_qty,hsn_code
    with open(OUTPUT_CSV, 'w', newline='', encoding='utf-8') as f:
        writer = csv.writer(f)
        writer.writerow(['brand', 'series', 'variant_name', 'mrp', 'std_pkg_qty', 'hsn_code'])
        
        for item_path in items:
            brand = "Generic"
            series = "General"
            variant_name = item_path[-1]
            
            if len(item_path) >= 3:
                brand = item_path[0]
                series = " - ".join(item_path[1:-1])
            elif len(item_path) == 2:
                brand = item_path[0]
                series = "General"
                
            # Default values for missing data
            mrp = 0
            std_pkg_qty = 1
            hsn_code = ""
            
            writer.writerow([brand, series, variant_name, mrp, std_pkg_qty, hsn_code])
            
    print(f"Successfully wrote {len(items)} items to {OUTPUT_CSV}")

if __name__ == "__main__":
    main()
