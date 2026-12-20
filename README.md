# Billit

Billit is a point-of-sale and retail management app for billing, inventory, GST, reporting, backups, and printer workflows. It uses SQLite for local data storage and includes billing, inventory, reporting, backup, and printer workflows.

![Billit app logo](assets/icon/billit_logo.svg)

## Features

### Billing and invoices

- Search the product catalog and add items to a shopping cart.
- Track quantities against available stock and prevent adding more than the remaining stock.
- Enter customer name and phone number, apply a discount, and choose Cash, Card, or UPI.
- Calculate the sale total, product cost, and profit; completing a sale records the invoice and updates stock.
- Browse saved invoices, edit or delete an invoice, and generate a PDF or print a receipt.
- Look up customers by name or phone number and review their past invoices.

### Products and inventory

- Add and edit products with a name, selling price, cost price, stock quantity, category, and subcategory.
- Organize products with category, subcategory, and unit filters; search by product name.
- Track products sold by pieces (`pcs`), kilograms (`kg`), or square feet (`sqft`).
- View the calculated difference between selling and cost prices while editing a product.

### Sales reports

- Review daily sales summaries; admins can also view monthly and yearly summaries and navigate to other reporting periods.
- See revenue, profit, and invoice counts for the selected reporting period.
- Browse recorded sales and access invoice actions from the report views.

### Expenses and employee payroll

- Record business expenses with an amount, description, date, and category.
- Use built-in expense categories such as rent, utilities, transport, supplies, maintenance, and miscellaneous, or add a category.
- Browse expenses for Today, This month, Last month, This year, All time or a custom date range, with the total, entry count and average. A category breakdown (tap a category to filter), search by note, category or amount, and sorting by date or amount are included; tap an entry for details or to delete it.
- Export what is on screen as a CSV (opens in Excel or Google Sheets) or a PDF report with a summary, category table and full list.
- Add employees as daily-wage or monthly-salary staff, set their pay amount, edit their pay type or amount, and delete employee records.
- Record daily wage payments and monthly salary payments, with summaries of employees and payments for the current day or month.
- Review payroll/expense totals by day, month, or year, including daily wages, monthly salaries, other expenses, and net expenses.

### Backup, printer, and account tools

- Back up products, sales, expenses, and employee records to Google Drive, browse available backups, and restore a selected backup.
- Configure recurring Google Drive backups by interval. Restoring replaces current business data, so keep a current backup before restoring.
- Scan paired Bluetooth devices and select a default thermal printer.
- Change account passwords through the admin account.
- Access the in-app Help and FAQ.

### Accounts and access

- Set up admin and worker accounts on first launch.
- Admins have access to the Archive area for expenses, payroll, backups, customer lookup, and account tools. Workers see the Billing, Products, and Reports tabs, with daily reports.

## Requirements

- Flutter SDK with Dart **3.3 or later**
- A supported Flutter target, such as Chrome or an Android device/emulator

## Getting started

1. Clone this repository and open the project directory:

   ```bash
   git clone <repository-url>
   cd <repository-directory>
   ```

2. Install dependencies:

   ```bash
   flutter pub get
   ```

3. Run the app:

   ```bash
   # Web
   flutter run -d chrome

   # Android (replace with your connected device or emulator ID)
   flutter run -d <device-id>
   ```

On first launch, choose separate local admin and worker passwords. On upgrade, the admin signs in first if an account still has its original default password. Replace those defaults and configure a personal recovery answer in Settings. Recovery stays disabled until a personal answer is configured.

Automatic Drive backups run at startup, resume and periodically while Billit is open and connected. The backup screen shows the latest successful backup. Safety copies are listed separately from the regular backups used for Restore Latest.

## Development

Data is stored in SQLite through `lib/data/`: `schema.dart` defines the tables and `database.dart` exposes them as `Db.products`, `Db.sales`, `Db.settings` and so on. There is no code generation. After changing a model, update its table in `schema.dart` (add a migration and bump `schemaVersion`) and its row mapping in `entity_stores.dart`.

On the web the database runs on `web/sqlite3.wasm`, which must match the `sqlite3` version in `pubspec.yaml`; download it from the [sqlite3.dart releases](https://github.com/simolus3/sqlite3.dart/releases) when upgrading the package.

Run the test suite with:

```bash
flutter test
```

## Project structure

```text
lib/
  models/       Data models
  data/         SQLite schema, stores, and the one-time Hive import
  screens/      App screens and feature tabs
  services/     Authentication, billing, backups, PDFs, and printing
  widgets/      Reusable UI components
  main.dart     App initialization and root widget
test/           Flutter tests
assets/         App icons and other bundled assets
```

## Data and backups

The app stores business data locally in a SQLite database (`billit.db` in the app's support directory; IndexedDB on the web). Installations that used the earlier Hive storage are copied into SQLite automatically on the first launch after updating; the old Hive files are left in place. Export backups regularly and store them somewhere safe. Google Drive backup requires signing in to a Google account and an available Google Sign-In configuration for the target platform.

## Android launcher icon

The Android launcher icon is generated from `assets/icon/billit_icon.png` using the
`flutter_launcher_icons` configuration in `pubspec.yaml`. After changing the
icon artwork or launcher-icon configuration, regenerate the Android resources:

```powershell
flutter pub get
dart run flutter_launcher_icons
flutter clean
flutter build apk --release
```

If an already-installed Android launcher continues showing the previous icon,
uninstall the old Billit app before installing the newly built APK. Some launchers
cache application icons.

## Android updates

The manual GitHub release workflow uses the existing keystore. Configure repository secrets BILLIT_KEYSTORE_BASE64 (the original keystore encoded as base64), CM_KEYSTORE_PASSWORD, CM_KEY_ALIAS and CM_KEY_PASSWORD. It stops when these are missing. Codemagic and local Gradle signing settings remain unchanged. Previously generated temporary keys cannot be recovered from an APK. Back up and verify shop data before changing installations.
