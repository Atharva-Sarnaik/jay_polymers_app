const fs = require('fs');
const csv = require('csv-parser');
const { Client } = require('pg');
const readline = require('readline');

const PROJECT_ID = 'rhyayyhodpsrzmqnlhvi';
const CSV_FILE_PATH = '../jay-polymers-consolidated-inventory-2026-v2.csv';

const rl = readline.createInterface({
  input: process.stdin,
  output: process.stdout
});

async function main() {
  console.log("=== Jay Polymers CSV Direct Uploader ===");
  console.log("This uses a direct Database connection to bypass all security rules.");
  
  rl.question('Enter Database Password: ', async (password) => {
    rl.close();
    
    // Ensure the password string is URI encoded in case it has special characters
    const encodedPassword = encodeURIComponent(password.trim());
    const connectionString = `postgresql://postgres:${encodedPassword}@db.${PROJECT_ID}.supabase.co:5432/postgres`;
    
    const client = new Client({
      connectionString: connectionString,
    });
    
    try {
      console.log("\nConnecting to database...");
      await client.connect();
      console.log("Connected successfully! Starting upload...");
      
      await processCsv(client);
      
    } catch (err) {
      console.error("Failed to connect:", err.message);
    } finally {
      await client.end();
    }
  });
}

async function processCsv(client) {
  return new Promise((resolve, reject) => {
    const rows = [];
    
    fs.createReadStream(CSV_FILE_PATH)
      .pipe(csv())
      .on('data', (data) => rows.push(data))
      .on('end', async () => {
        console.log(`Parsed ${rows.length} rows from CSV.`);
        
        const brandsMap = new Map(); // name -> id
        const seriesMap = new Map(); // brandId_seriesName -> id
        
        try {
          // Pre-fetch existing brands and series to avoid duplicates
          const existingBrands = await client.query('SELECT id, name FROM brands');
          for (const row of existingBrands.rows) {
            brandsMap.set(row.name.toLowerCase(), row.id);
          }
          
          const existingSeries = await client.query('SELECT id, brand_id, name FROM series');
          for (const row of existingSeries.rows) {
            seriesMap.set(`${row.brand_id}_${row.name.toLowerCase()}`, row.id);
          }
          
          let count = 0;
          
          // Bulk Insert Strategy: we will insert one by one or prepare statements, 
          // but since there's 5000+ we'll process them in chunks or transaction.
          await client.query('BEGIN');
          
          for (const row of rows) {
            const brandName = (row['Brand'] || 'Generic / Unspecified').trim();
            const seriesName = (row['series'] || 'General').trim();
            let variantName = (row['Product Name'] || '').trim();
            const size = (row['Size'] || '').trim();
            
            if (size) {
              variantName = `${variantName} (${size})`;
            }
            
            const mrpRaw = String(row['MRP'] || '0').replace(/,/g, '');
            const mrp = parseFloat(mrpRaw) || 0;
            const std_pkg_qty = 1;

            if (!variantName) continue;
            
            const brandKey = brandName.toLowerCase();
            let brandId = brandsMap.get(brandKey);
            
            if (!brandId) {
              const res = await client.query(
                'INSERT INTO brands (name) VALUES ($1) RETURNING id',
                [brandName]
              );
              brandId = res.rows[0].id;
              brandsMap.set(brandKey, brandId);
            }
            
            const seriesKey = `${brandId}_${seriesName.toLowerCase()}`;
            let seriesId = seriesMap.get(seriesKey);
            
            if (!seriesId) {
              const res = await client.query(
                'INSERT INTO series (brand_id, name) VALUES ($1, $2) RETURNING id',
                [brandId, seriesName]
              );
              seriesId = res.rows[0].id;
              seriesMap.set(seriesKey, seriesId);
            }
            
            await client.query(
              'INSERT INTO variants (series_id, name, mrp, std_pkg_qty) VALUES ($1, $2, $3, $4)',
              [seriesId, variantName, mrp, std_pkg_qty]
            );
            
            count++;
            if (count % 1000 === 0) {
              console.log(`Processed ${count} items...`);
            }
          }
          
          await client.query('COMMIT');
          console.log(`Successfully uploaded ${count} items!`);
          resolve();
          
        } catch (error) {
          await client.query('ROLLBACK');
          console.error("Transaction failed, rolled back:", error);
          reject(error);
        }
      });
  });
}

main();
