export const modules = [
  {
    slug: "piggery",
    label: "Piggery",
    permission: "production.view",
    tables: [
      { table: "pig_batches", label: "Pig Batches", columns: ["batch_code", "breed", "current_population", "status"] },
      { table: "pig_matings", label: "Recent Matings", columns: ["mating_code", "mating_date", "method", "outcome"] },
      { table: "pig_farrowings", label: "Recent Farrowings", columns: ["farrowing_code", "farrowing_date", "total_born", "surviving", "litter_code"] }
    ]
  },
  {
    slug: "poultry",
    label: "Poultry",
    permission: "production.view",
    tables: [
      { table: "poultry_batches", label: "Poultry Batches", columns: ["batch_code", "bird_type", "current_population", "status"] },
      { table: "poultry_feed_purchases", label: "Feed Purchases", columns: ["feed_type", "quantity", "total_amount", "purchase_date"] }
    ]
  },
  {
    slug: "crops",
    label: "Crop production",
    permission: "production.view",
    tables: [
      { table: "planting_cycles", label: "Planting Cycles", columns: ["cycle_code", "crop_name", "planting_date", "status"] },
      { table: "crop_activity_records", label: "Crop Activities", columns: ["activity_type", "activity_date", "method", "material_name", "total_cost"] },
      { table: "harvests", label: "Harvests", columns: ["harvest_date", "total_quantity", "damaged_quantity", "saleable_quantity", "storage_location"] }
    ]
  },
  {
    slug: "feed-production",
    label: "Feed Production",
    permission: "production.view",
    tables: [
      { table: "feed_production_batches", label: "Production Batches", columns: ["batch_code", "production_date", "feed_type", "output_quantity_kg", "status"] }
    ]
  },
  {
    slug: "inventory",
    label: "Inventory",
    permission: "inventory.view",
    tables: [
      { table: "inventory", label: "Stock Levels", columns: ["product_id", "quantity_on_hand", "quantity_reserved", "quantity_available"] }
    ]
  },
  {
    slug: "sales",
    label: "Sales",
    permission: "sales.view",
    tables: [
      { table: "sales", label: "Sales Records", columns: ["sale_number", "sale_type", "total_amount", "sold_at"] }
    ]
  },
  {
    slug: "orders",
    label: "Orders",
    permission: "orders.view",
    tables: [
      { table: "orders", label: "Orders", columns: ["order_number", "status", "payment_status", "total_amount"] }
    ]
  },
  {
    slug: "bookings",
    label: "Egg bookings",
    permission: "bookings.view",
    tables: [
      { table: "bookings", label: "Egg Bookings", columns: ["booking_number", "requested_crates", "fulfilled_crates", "status"] }
    ]
  },
  {
    slug: "finance",
    label: "Finance",
    permission: "finance.view",
    tables: [
      { 
        table: "finance_records", 
        label: "Operating Expenses", 
        columns: ["description", "amount", "transaction_date"],
        filter: { column: "record_type", value: "expense" }
      },
      { 
        table: "finance_records", 
        label: "Other Income", 
        columns: ["description", "amount", "transaction_date"],
        filter: { column: "record_type", value: "other_income" }
      },
      { 
        table: "farm_capital_assets", 
        label: "Capital Assets", 
        columns: ["asset_name", "asset_category", "acquisition_date", "acquisition_cost", "status"] 
      }
    ]
  },
  {
    slug: "payments/claims",
    label: "Payment Verification",
    permission: "payments.verify",
    tables: [
      { table: "customer_payment_claims", label: "Payment Claims", columns: ["status", "amount", "method", "created_at"] }
    ]
  },
  {
    slug: "logistics",
    label: "Deliveries",
    permission: "logistics.deliveries.view",
    tables: [
      { table: "deliveries", label: "Deliveries", columns: ["delivery_number", "status", "scheduled_at", "delivered_at"] }
    ]
  },
  {
    slug: "vehicles",
    label: "Vehicles",
    permission: "vehicles.view",
    tables: [
      { table: "vehicles", label: "Vehicles", columns: ["registration_number", "vehicle_name", "vehicle_type", "status"] }
    ]
  },
  {
    slug: "staff",
    label: "Staff",
    permission: "staff.view",
    tables: [
      { table: "staff", label: "Staff Members", columns: ["employee_code", "job_title", "employment_status", "date_hired"] }
    ]
  },
  {
    slug: "reports",
    label: "Reports",
    permission: "reports.view",
    tables: [],  // Reports page is custom, not a table view
  },
  {
    slug: "settings",
    label: "Settings",
    permission: "settings.manage",
    tables: [
      { table: "branches", label: "Branches", columns: ["name", "code", "address", "phone", "email"] }
    ]
  },
] as const;