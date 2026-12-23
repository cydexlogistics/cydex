# Cydex App Features for Mobile Design

Every screen, feature and rule of the Cydex app for customers, vendors and riders, as of December 2026. It is written for designing the mobile app: the look can change, but the app must behave **exactly** like the web app described here, from sign-up and verification to placing, accepting and delivering orders, challenges, referrals and hire purchase.

It replaces `APP_FEATURES.md` (October 2026). Everything that file covered is here, updated, plus everything added since. [What's new since October](#whats-new-since-october-2026) lists the changes.

**How to read it**
- Each role has a section with its screens. For every screen: what it **shows**, what people can **do**, the **states** to design (loading, empty, error, blocked), and the **rules** behind it.
- Text in quotes ("Like this") is the wording the app uses today. Keep the meaning; the wording can be polished.
- Every rule is enforced by the database, not by the screens. A mobile app gets the same behaviour by calling the same functions; the screens only need to show the results and the database's messages.
- Deeper detail lives in [ORDER_FLOW.md](ORDER_FLOW.md), [VERIFICATION.md](VERIFICATION.md), [NOTIFICATIONS.md](NOTIFICATIONS.md), [ADDRESS_HANDLING.md](ADDRESS_HANDLING.md) and [ADMIN.md](ADMIN.md). [TEST_SCENARIOS.md](TEST_SCENARIOS.md) is a step-by-step acceptance checklist.

## Contents

1. [What's new since October 2026](#whats-new-since-october-2026)
2. [How the backend works](#2-how-the-backend-works)
3. [Roles and navigation](#3-roles-and-navigation)
4. [Accounts](#4-accounts)
5. [Onboarding and verification (vendors and riders)](#5-onboarding-and-verification-vendors-and-riders)
6. [Addresses and maps](#6-addresses-and-maps)
7. [Customer](#7-customer)
8. [Vendor](#8-vendor)
9. [Rider](#9-rider)
10. [Shared features](#10-shared-features)
11. [Order lifecycle](#11-order-lifecycle)
12. [Money rules](#12-money-rules)
13. [Numbers, limits and timings](#13-numbers-limits-and-timings)
14. [Backend reference](#14-backend-reference)
15. [What a native app must do differently](#15-what-a-native-app-must-do-differently)
16. [Admin (web only) and how it affects the app](#16-admin-web-only-and-how-it-affects-the-app)
17. [Not built, hidden or coming soon](#17-not-built-hidden-or-coming-soon)

---

## What's new since October 2026

| Area | Change | Where |
|---|---|---|
| Order flow | Riders are alerted and can accept **as soon as the vendor accepts**, while the food is still being prepared ("Being prepared"). "Ready" is no longer a step customers see. | [7](#7-customer), [8](#8-vendor), [9](#9-rider), [11](#11-order-lifecycle) |
| Order flow | New step **Rider at the vendor** (`at_vendor`): the rider taps **I'm at the vendor** (Express: **I'm at the pickup point**). The vendor (or Express sender) gets an urgent alert. | [9.5](#95-current-delivery) |
| Order flow | Vendors **Mark ready** at any point after accepting, before or after a rider accepts. The rider is told **Order is ready**. | [8.3](#83-order-screen) |
| Checkout | If no rider is free, every offline verified rider is called online first, and checkout waits up to a minute ("Looking for a rider near you…") before saying riders are busy. | [7.6](#76-checkout-deliver-to-step) |
| Rewards | **Achievements** for everyone and **daily and weekly challenges** for riders, paying a wallet bonus or a personal discount. | [10.5](#105-rewards-achievements-and-challenges) |
| Referrals | Every account has a referral code and sign-up link. Referrers are paid when the new account reaches a goal. | [10.6](#106-referrals) |
| Hire purchase | Riders can be put on a plan (a bike, a phone) repaid from their wallet, with a **Repayments** screen, Repay now and Pay off. Withdrawals are limited while a plan is active. | [10.7](#107-hire-purchase-riders) |
| Support | Live **Support chat** with the Cydex team for every role. | [10.3](#103-support-chat) |
| Promotions | Minimum order, email-domain limits, vendor partnerships, product discounts by vendors. | [10.4](#104-promotions-coupons-and-offers-for-you) |
| Riders | Daily delivery goal, idle riders set offline, "Go online", challenges on Current Deliveries. | [9](#9-rider) |
| Accounts | Check-your-email page, change password, set-password page for accounts created by an admin, suspended customers. | [4](#4-accounts) |
| Manual orders | Admins log WhatsApp orders. If a vendor or rider is credited, they see it marked **WhatsApp order**. | [8.2](#82-orders-list), [9.6](#96-my-deliveries-history) |
| Photos | Every photo is shrunk on the device before upload and stored as a file. | [10.10](#1010-photos-and-uploads) |
| Installed app | Bottom tab bar, app-icon badge, urgent sounds. | [3](#3-roles-and-navigation), [10.1](#101-notifications) |
| Analytics | The app reports each "app open" so admins can see usage. | [4.9](#49-app-open-tracking) |

---

## 2. How the backend works

Cydex runs on **Supabase**. The mobile app needs **no new server**: it talks to the same Supabase project as the website. Use the official Supabase client (Flutter, React Native, Swift or Kotlin) with two public settings per environment:

| Setting | Where it comes from |
|---|---|
| Supabase URL | `https://<project-ref>.supabase.co` (Supabase dashboard → Project Settings → API) |
| Anon (publishable) key | Same page. Public by design: the database's security rules decide what it can do. |

There are two projects: **dev** (for development builds) and **production** (for store builds). Never put a secret key (service_role, Squad, Brevo, the VAPID private key) in the app.

The app talks to the backend in six ways:

| Way | Used for | How |
|---|---|---|
| **Auth** | Sign up, log in, sessions, password reset and change | `supabase.auth.*` |
| **Database functions (RPC)** | Every action that changes an order or money, every price, every quote | `supabase.rpc('name', { p_...: ... })` |
| **Tables** | Reading lists (orders, products, notifications) and simple edits of your own data (profile, addresses, products, bank accounts) | `supabase.from('table')`, limited by row-level security to what that user may see |
| **Edge Functions** | Anything that needs a secret: Squad payments, withdrawals, virtual accounts | `supabase.functions.invoke('name', { body })` |
| **Realtime** | Live order status, notifications, support messages | Postgres-changes subscriptions |
| **Storage** | Store logo and banner, product photos, profile photos, verification documents | `supabase.storage.from('bucket')` |

- Exact argument and return types for every table and function are in `src/integrations/supabase/types.ts`. Function arguments are passed **by name** and start with `p_`.
- **Errors:** when something isn't allowed, the database returns a plain-English message, for example "Orders can only be cancelled before the vendor accepts them". Show it as it is.
- **Times** are Nigerian time (Africa/Lagos, UTC+1 all year) everywhere: opening hours, challenges resetting, broadcasts, dates shown.
- **Money** is in naira (₦), shown with thousands separators (₦6,600). Amounts are stored to the kobo.
- **Lists** show 10 rows per page with page controls.

---

## 3. Roles and navigation

Every account has one role, chosen at sign-up: **customer**, **vendor** or **rider** (stored in lowercase in `profiles.role`). Admins are invited by other admins and use the web app only.

### Menus

The full menu for each role (the web app's side menu; on mobile this is what **More** opens):

| Customer | Vendor | Rider |
|---|---|---|
| Home | Dashboard | Dashboard |
| Orders | Orders | Available Orders |
| Notifications | Products | Current Deliveries |
| Cydex Express | Request Rider | Notifications |
| Wallet | Notifications | Earnings |
| Rewards | Wallet | **Repayments** (only while the rider has an active hire-purchase plan) |
| Support | Rewards | Support |
| Profile | Support | Profile |
| | Settings | |

The profile menu (avatar) also links to the account page: **Profile** for customers and riders, **Settings** for vendors, and **Log out** (with a confirmation).

### Bottom tab bar (installed app)

Four shortcuts per role, plus **More**, which opens the full menu:

| Customer | Vendor | Rider |
|---|---|---|
| Home | Dashboard | Dashboard |
| Orders | Orders (badge: new orders to accept) | Available orders (badge: orders available) |
| Cydex Express | Products | Earnings |
| Rewards | Request a rider | Profile |
| More | More | More |

- A tab is highlighted on its own screen and its sub-screens (for example Home stays highlighted on a vendor's store page and product pages).
- **Badges:** vendors see the number of paid orders waiting to be accepted on Orders; riders see the number of available orders on Available orders. **Support** shows unread chat replies, and **More** shows it too when Support isn't on the bar.
- **Notifications** shows the unread count, capped at "9+". On mobile, a bell in the top bar opens Notifications.

### Gates before the menus

Before any of these screens, the app checks, in this order:
1. **Signed in?** Otherwise the login screen.
2. **Right role for this screen?** Otherwise that role's home.
3. **Customers:** suspended? Then the **Account suspended** screen.
4. **Vendors and riders:** onboarding submitted? Otherwise onboarding. Allowed in (see [5.3](#53-verification-statuses))? Otherwise the verification status screen.
5. **Riders:** location allowed? Otherwise the location screen covers everything ([9.1](#91-location-and-being-online)).

---

## 4. Accounts

### 4.1 Sign up

**Fields**
- Full name
- Email
- Password and Confirm password
- **I want to join as a**: Customer, Vendor or Rider (a three-way choice; required: "Choose how you want to join.")
- **Referral code (optional)**: "From someone joining as the same kind of account as you."

**Rules**
- All fields required ("Please fill out all fields"); passwords must match ("Passwords do not match") and be at least 6 characters.
- A **referral link** (`/auth?ref=CODE&role=…`) opens Sign up with the code filled in. The person still picks their role themselves.
- If a referral code is entered, it is checked first with `check_referral_code(p_code, p_role)`. If it can't be used, sign-up stops and shows why, for example "That code is for vendors".
- **Call:** `supabase.auth.signUp({ email, password, options: { data: { name, role, referral_code }, emailRedirectTo } })`. The role must be lowercase. The database creates the profile, the wallet, notification settings and a referral code, and sends the welcome notification and email.
- Sign-up can never create an admin.

### 4.2 Check your email

After sign-up, every role goes to **Check your email**:
- Explains the confirmation link: "Can't find it? Check your spam or promotions folder." "The link can only be used once. If it has expired, resend it below." "Wrong email address? Go back and sign up again with the right one."
- **Resend email** button, with a countdown ("Resend email in 42s"): once a minute.
- **Go to Login**.
- Logging in before confirming resends the link and shows this screen again.
- The link brings them back to the login screen with "Your email is confirmed. Log in to continue." An expired or used link shows "That confirmation link has expired or was already used. Log in, or sign up again for a new link." The confirmed session is signed out, so they log in themselves.

### 4.3 Log in and sessions

- Email and password (`supabase.auth.signInWithPassword`). Missing either: "Please enter both email and password".
- On launch, a signed-in user goes straight to their role's home. Vendors and riders go through the gates in [3](#gates-before-the-menus).
- After login the app calls `ensure_my_wallet`, then the `squad-virtual-account` Edge Function (no body) to create a virtual bank account if they don't have one. Neither blocks the app.

### 4.4 Forgot password

1. **Reset Password** screen: email → `supabase.auth.resetPasswordForEmail(email, { redirectTo })`. Then "Check your email for the reset link", with **Back to Login**.
2. The link opens **Choose a new password**: new password and confirm (at least 8 characters; "The passwords don't match.") → `supabase.auth.updateUser({ password })`.
3. Then sign them out and show login with "Password updated. Log in with your new password."
4. An expired link offers **Send a new link** and **Back to login**.

### 4.5 Set password (accounts made by an admin)

An admin can register a vendor or rider ([5.5](#55-accounts-registered-by-an-admin)). Supabase emails them a confirmation link that opens the same set-password screen: "Your email is confirmed. Choose a password to finish setting up your account." They then land on their dashboard with no onboarding.

### 4.6 Profile and phone

- `profiles`: name, email, **phone**, avatar, role, status.
- The email can't be changed in the app: "Your login email. Contact support to change it."
- Phone format: a full Nigerian number, for example 08012345678 ("Enter a valid phone number, e.g. 08012345678.").
- **A phone number is required** before:
  - a customer can check out or book Cydex Express;
  - a vendor can accept orders or request riders;
  - a rider can accept deliveries.
  The database refuses these without one. Show a notice linking to the profile, and disable the button ("Add a phone number to your profile first").

### 4.7 Security tab (every role)

- **Change password:** current password, new password (at least 8 characters, different from the current one) and confirm. Wrong current password: "That isn't your current password." They stay logged in on this device.
- **Two-factor authentication:** shown as "Coming soon", switched off.

### 4.8 Suspension

- An admin can suspend any account, with a reason.
- **Customers** (`profiles.status = 'suspended'`): every customer screen is replaced by **Account suspended** with the reason and **Check again**. The database refuses new orders from them. They get a notification and an email.
- **Vendors and riders** (`verifications.status = 'suspended'`): the verification status screen shows "Account suspended" with the reason. Riders are also set offline.
- **Reinstated:** everything works again; vendors and riders return to their status before the suspension.

### 4.9 App-open tracking

Each signed-in customer, vendor and rider calls `track_app_open(p_platform)` when the app starts, when it comes back to the foreground, and every few minutes while it's open. The server counts a gap of 30 minutes or more as a new open. Admins aren't tracked. Nothing is shown to the user; it feeds the admin Metrics page.

### 4.10 Appearance

Profile → Preferences (vendors: Settings → Preferences) has **Change theme**: light, dark or system.

---

## 5. Onboarding and verification (vendors and riders)

Detailed rules: [VERIFICATION.md](VERIFICATION.md). Until onboarding is submitted, vendors and riders only see onboarding.

### 5.1 Vendor onboarding: "Set up your store"

"Tell us about your business. This is what customers will see."

| Section | Fields |
|---|---|
| **Store details** | **Store name*** ("Customers see this name." Saved as their profile name), **Phone number*** |
| **Business category*** | From the admin's list (Restaurant, Shop). It decides which product categories they can use. |
| **Logo* and banner** | Logo required ("Upload your logo to continue."), banner optional. "Shown on your store page and in customers' vendor lists." |
| **Opening hours and preparation time** | Each day open or closed, opening and closing time (closing after midnight is allowed), and preparation time in minutes. "You can change these any time in Settings." |
| **Registration** | **Is this a registered business?*** Yes or No. Yes: upload a **Business licence (CAC certificate)***. |

- **Submit for verification**: `submit_vendor_onboarding(...)` and `set_vendor_hours(p_prep_time_minutes, p_opening_hours)`. Files go to the `verification-docs` bucket first.
- **With a licence:** status `pending`, they see **Awaiting verification**.
- **Without a licence:** status `unverified`: straight into the dashboard, listed to customers without the verified badge. They can apply later from Settings (**Add business licence**).
- Business categories come from `vendor_business_categories`.

### 5.2 Rider onboarding: "Become a Cydex rider"

"We check every rider before their first delivery. This takes a few minutes."

| Section | Fields |
|---|---|
| **Contact and address** | **Phone number***, **Home address*** (map pin; "Add your home address to continue.") |
| **Vehicle** ("How you'll make deliveries.") | **Vehicle type** from the admin's list (Walking, Bicycle, Petrol bike, Electric bike, …). Walking needs nothing else. Others need **Colour*** and a **Photo of your vehicle***. Types the admin marks as needing registration also need a **Registration number*** (e.g. LSD-123-AB) and a **Vehicle registration document***. |
| **Government ID** ("Only Cydex admins can see this document.") | **ID type***: National ID, passport, voter's card or driver's licence, and a **Photo or scan of the ID*** |

- `submit_rider_onboarding(...)`. Riders are always `pending` after submitting.
- Uploads: PDF, PNG, JPG or WebP, up to 5 MB ("Document uploaded").

### 5.3 Verification statuses

| Status | Vendor | Rider |
|---|---|---|
| *(not onboarded)* | Onboarding | Onboarding |
| `pending` | Uploaded a licence: **Awaiting verification**, told to watch their email. A vendor already trading as unverified keeps trading while it's reviewed. | **Awaiting verification** |
| `unverified` | Full access, no verified badge. | – |
| `verified` | Full access with the **verified badge**. | Full access: can see and accept orders. |
| `rejected` | **Verification not approved**, "Reason: …", **Edit and resubmit** (back to `pending`) | Same |
| `suspended` | **Account suspended**, "Reason: …", no access | Same; also set offline |

- The status screen has **Check again** to reload the status, and **Edit my details** where they can change what they submitted.
- **Enforced by the database:** only `verified` or `unverified` vendors (or pending vendors already trading) are listed, receive and accept orders, and request riders. Only `verified` riders see orders, get alerts and accept deliveries.
- Customers see **Verified** or **Unverified** on every vendor card and store page, and can filter with **Verified only**.

### 5.4 Verification card (after onboarding)

Vendors see it in **Settings → Account**, riders in **Profile**.
- **Shows:** the status and what was submitted: business category and registered business (vendors); how they deliver, colour, vehicle photo, registration number and document (riders); ID type and the licence or ID document (each "Not uploaded" if missing). Documents open in a viewer.
- **Messages:** "You haven't submitted your verification details yet." / "Your licence is being reviewed. You can keep selling meanwhile." / "Cydex is reviewing your details. We'll let you know by email and notification."
- **Button:** **Complete verification**, **Add business licence** (unverified vendors) or **Update verification details**.
- **Warn first:** changing details sends the account back for review. "Are you sure you want to update your verification details? Your updated details go to Cydex for review." Onboarding repeats the warning ("you won't have access to your dashboard until it's approved again") with **Keep my current details**.

**Emails** at each step (unless email notifications are off): "We're reviewing your details", "You're verified", "Your verification wasn't approved" (with the reason), "Your account is suspended" (with the reason), "Your account is active again".

### 5.5 Accounts registered by an admin

An admin can create a vendor or rider with everything onboarding asks for. They get Supabase's confirmation email, set a password ([4.5](#45-set-password-accounts-made-by-an-admin)) and go straight to their dashboard: no onboarding, no review. Riders and licensed vendors start `verified`; vendors without a licence start `unverified`.

---

## 6. Addresses and maps

Detail: [ADDRESS_HANDLING.md](ADDRESS_HANDLING.md).

### The address picker (every role)
- **Search:** Google Places suggestions, limited to Nigeria, biased to the area on the map. "Search for your hostel, street or building".
- **Map with a fixed centre pin:** the user drags the map under it; the address under the pin is looked up automatically. "Search for your address, then drag the map so the pin sits exactly where your delivery should go."
- **Use my location** centres the map on GPS ("Could not get your location. Allow location access or search instead.").
- **Label** (customers only): Home, Hostel, Office or custom ("e.g., Mum's place"). Vendors get `Store` and riders `Home` automatically.
- **Directions for the rider (optional)**: "e.g., Block C, Room 205, or Shop 12 beside the blue gate."
- If search fails: "Address search failed. You can still move the pin on the map."
- The map opens on the University of Ibadan until something is picked.

### Rules
- Stored in `addresses`: label, place name, formatted address, street, city, state, country, place id, latitude, longitude, directions, default flag.
- **Customers:** any number, exactly one default. The first is the default; deleting the default promotes the most recently added one ("This is your default address. Your most recently added address will become the new default.").
- **Vendors and riders:** exactly one address (store / home). A second is refused: "Vendors and riders can only have one address. Update the existing one instead."
- Orders keep a **copy** of the address, so editing a saved address never moves a past or live delivery.

### First-login prompts
- **Customers** with no address: "Where should we deliver?" It becomes their default. **Not now** hides it until the next session.
- **Vendors** with no store address: "Where is your store? Set your store location so riders know where to pick up orders."

---

## 7. Customer

### 7.1 Home

**Shows (top to bottom)**
- **Deliver to bar** ([7.2](#72-deliver-to-bar-and-delivery-range)).
- **Offers for you** ([10.4](#104-promotions-coupons-and-offers-for-you)): promotions they can still use, from `my_promotions`. Automatic ones say "Applied automatically"; coupons show the code with a copy button ("Code SAVE20 copied"). Each shows uses and places left, any minimum order ("orders of ₦5,000 or more"), partner vendors' names and the end date.
- **Stats:** Active orders (in progress), Delivered (orders received), Total orders (orders placed).
- **"Order from vendors near you"** sections, from `vendor_cards_near_address(p_address_id)` for their default address:
  - **Vendors nearby**: the closest 4 ("Closest to Hostel A").
  - **Popular vendors**: most paid orders in the last 30 days, top 4 ("Most ordered from in the last 30 days").
  - **Other vendors**: everyone else in range ("More vendors within 7 km").
- **See all vendors** button.

**Vendor card:** banner (grey without one), square logo, store name, Verified or Unverified, rating, distance, store address (as text), product count and categories, **Open/Closed**, today's hours and "Ready in about 20 min" (from `vendor_hours_info(p_vendor_ids)`).

**States**
- No address: "Add your delivery address" with **Add delivery address**.
- No vendors in range: "No vendors within 7 km of your delivery address. Try another address from the "Deliver to" bar."

### 7.2 Deliver to bar and delivery range

- At the top of every customer screen. Shows the default address; its menu switches the default, adds an address or opens **Manage addresses** (Profile → Addresses).
- **Delivery range:** vendors are listed only if they're within the **longest trip of any active delivery mode** from the chosen address (5 km to start with; set per vehicle type by the admin).

### 7.3 All vendors

- "Choose Your Vendor": the full list in range, with search ("Search vendors or categories..."), a category filter (All Vendors first) and **Verified only**.
- Empty: "No vendors found".

### 7.4 Vendor page (storefront)

**Shows**
- From `vendor_storefront(p_vendor_id, p_address_id)`: banner, logo, name, verified, rating, address, distance.
- **Hours:** Open/Closed, today's hours, the whole week (from `vendor_hours_info`).
- **Estimated delivery** ("Estimated delivery 20–35 min", from `delivery_eta(p_vehicle_type, p_distance_km, p_prep_minutes)`) and "Ready in about 15 min".
- **Products** for that vendor only, with search ("Search products...") and category filters. Sort: Recommended, Price low to high, Price high to low.
- **Product card:** image (or the business category's icon on grey), name, price. **Discounted** products show the old price crossed out and "20% off" or "₦500 off".
- **Unavailable products** still show, greyed out and labelled **Out of stock** or **Unavailable**, with Add to cart disabled. Available products come first.

**Rules**
- **Closed vendor:** a notice says they can browse but can only order during opening hours ("This vendor is closed right now. You can order when they open."). Checkout is disabled and the database refuses the order.
- A vendor who hasn't set hours counts as always open.
- **Rate vendor** appears when they have a delivered order from this vendor they haven't rated.

### 7.5 Product details and cart

**Product details:** image, name, description, price (with any discount), the vendor's rating with detailed ratings (Delivery, Quality), **Add to Cart**. Missing product: "Product Not Found".

**Cart**
- Kept on the device. **One vendor per cart:** adding from another vendor opens "One vendor per order" with **Keep current cart** or **Start new cart**. Browsing other vendors doesn't empty it.
- Quantity can't go over the stock of stock-tracked products ("Only 3 available").
- **Go to cart:** while the cart has items, a large button with the items total stays at the bottom of the screen ("Go to cart (₦6,600)"). The cart never opens by itself.
- **Cart screen:** items, delivery fee, Service Charge, any automatic discount and the total, priced for the default address by `checkout_quote`. Empty: "Your cart is empty" with **Browse Products**.

### 7.6 Checkout (Deliver to step)

1. **Address:** "Confirm your delivery address or choose another saved one." The default is preselected; **Add another address**. Picking another one applies to this order only.
2. **Quote:** `checkout_quote(p_vendor_id, p_address_id, p_items, p_vehicle_type, p_coupon_code)` returns:
   - prices: items, delivery fee, Service Charge, discount, total;
   - the delivery modes and which can be chosen;
   - the estimated delivery time;
   - whether the vendor is open and a rider is free;
   - the discount, and the coupon's status or reason;
   - the wallet/card split.
   `p_items` is `[{ product_id, quantity }]`. Prices always come from the database.
3. **Preferred delivery mode:** the active vehicle types (Walking shows as **EcoChampions**). **Bicycle is the default.** A mode can only be picked if a rider using it is free nearby and it goes far enough; otherwise it says why ("no rider free right now", "only goes up to 1.5 km").
4. **Estimated delivery time** as a range: the ride alone up to the ride plus preparation, rounded up to 5 minutes ("20–35 min").
5. **Discounts** ([10.4](#104-promotions-coupons-and-offers-for-you)):
   - an automatic promotion shows in a green **Offer applied** box with the saving;
   - their coupon codes are listed: "Codes you can use, tap one to apply it:";
   - a **Coupon code (optional)** field; a refused code shows the quote's reason;
   - promotions that don't apply say why: "For orders of ₦5,000 or more. Add ₦1,200 more to get it." / "Only for deliveries up to 3 km. This one is 4.2 km." / "Choose Bicycle to get it." / "Not used, because your coupon is applied. One discount applies per order." / "Not used, because another discount saves you more.";
   - uses left: "You can use it 2 times, including this order." / "This is the last time you can use it."
6. **No rider free:** before blocking, the app calls `call_riders_online(...)`, which sends every verified offline rider nearby an **Incoming order** alert ("Go online in Cydex now to take it"; each rider at most once every 10 minutes). It then shows **"Looking for a rider near you… We've let our riders know an order is coming. This can take up to a minute."** and checks again every 10 seconds for up to a minute. If a rider comes online, checkout carries on. Otherwise: "Our service is currently unavailable because all our riders are busy at the moment. Please check again later." The same happens in Cydex Express and Request a Rider.
7. **Other blocks:** the vendor is closed; the vendor is too far for every mode ("The longest delivery we do is 7 km") or has no store location; no phone on the profile ("Please add your phone number in your profile before placing an order").
8. **Payment split ("Paying: wallet first"):** the price breakdown shows "From your wallet −₦X" and then "Pay by card or transfer ₦Y", or "Nothing more to pay".
9. **Button:** "Continue to pay ₦Y" (card needed) or "Pay ₦X from wallet" (wallet covers it).
10. **Place order:** `place_order(p_vendor_id, p_address_id, p_items, p_special_instructions, p_vehicle_type, p_coupon_code)`.
    - Already `paid` (wallet covered it): "Order placed and paid from your wallet", go to the order screen.
    - Otherwise start the card payment ([10.9](#109-payments-squad)). If the card part isn't paid within **30 minutes**, the wallet part goes back to the wallet and the order is cancelled.
    - Stock is checked again: "Only 3 of Jollof left. Reduce the quantity in your cart."

### 7.7 Payment confirmation screen

After paying, Squad returns to this screen. It shows "Verifying Payment...", then **Order Confirmed!** / "Payment confirmed!", or **Payment Verification Failed** ("Failed to verify payment. Please contact support."). If the order was cancelled before the payment landed: "This order was cancelled, so your payment was refunded to your wallet." Button: **Go to Orders**.

### 7.8 Orders list

- "My Orders: Track and manage your orders", with **New Order**.
- Tabs: **All**, **Active**, **Completed**, **Cancelled** (cancelled and rejected).
- Search ("Search orders..."), status filter and time period (All Time, Last Week, Last Month, Last Year).
- **Each order:** number, status, vendor (or "Cydex Express" / "To Ada · …" for Express), total, address, payment status, delivery status, **View Details**, **Rate Vendor** (delivered and not yet rated).
- Empty states: "No orders yet", "No active orders", "No completed orders. Your completed orders will appear here.", "No cancelled orders. Cancelled and rejected orders will appear here."

### 7.9 Order screen

Live status (Realtime on the order) with a tracking timeline. What it shows:

- **Tracking timeline** with times. Customer orders: Order placed → Payment confirmed → Vendor accepted → Rider assigned → Rider heading to vendor → Rider at the vendor → Out for delivery → Rider is around → Delivered. Each step's line:

  | Step | Text |
  |---|---|
  | Placed | "Your order has been placed" |
  | Waiting for payment | "Waiting for payment confirmation" |
  | Paid | "Payment received. Waiting for the vendor to accept." |
  | Accepted | "The vendor is preparing your order. We're finding you a rider." |
  | Rider assigned | "A rider accepted your order" |
  | Heading to vendor | "Your rider is on the way to collect your order" |
  | At the vendor | "Your rider is at the vendor to collect your order" |
  | Out for delivery | "Your rider has your order and is on the way" |
  | Rider is around | "Your rider is nearby. Have your delivery code ready." |
  | Rejected | "Rejected by vendor", with the reason. "Your payment was refunded to your Cydex wallet." |
  | Cancelled | "Cancelled by customer" (or by Cydex, with the reason) |

- **Delivery code** (4 digits), shown once the vendor accepts: "Give this code to your rider when the order arrives. Only share it once you have your order." Once used: "Your rider confirmed the delivery."
- **Your rider** card once a rider accepts: name, photo, what they're doing and a **Call** button:
  - "Accepted your order and will head to the vendor shortly"
  - "On the way to the vendor to collect your order"
  - "At the vendor, collecting your order"
  - "On the way to you with your order"
  - "Is around with your order. Give them your delivery code."
  - No phone: "Phone number not available".
- **"Your rider is around"** banner when the rider taps I've arrived: "Meet your rider and give them the delivery code below once you have your order."
- **Estimated arrival** once picked up ("Around 2:45 PM").
- **Preferred delivery mode** chosen.
- **Items**, price breakdown, discount, wallet part and payment method.
- **Payment not completed** box with **Pay ₦…** for an unfinished card payment: "If you don't pay within 30 minutes, the wallet amount goes back to your wallet." ("We haven't received your payment yet. It can take a minute to show.")
- **Actions:**
  - **Cancel** (only while `pending`, before the vendor accepts): `customer_cancel_order(p_order_id, p_reason)`. Everything paid goes back to the wallet.
  - **Reorder:** adds the items back to the cart at today's prices ("None of these products are available right now").
  - **Download receipt**.
  - **Rate your rider** (delivered, not yet rated) and **Rate vendor**.

### 7.10 Ratings

- **Vendor rating** ("Rate Your Experience"): **Overall rating** (required), **Delivery speed**, **Product quality**, and an optional review ("Tell us more about your experience..."). One per delivered order. Already rated: "You have already rated Mama's Kitchen for order ORD-…".
- **Rider rating** ("How was your delivery?"): stars and an optional comment. One per delivered order. "Thanks for rating your rider!"
- **Rating pop-up at login:** once per session, `rider_rating_prompt()` returns the latest delivered order whose rider hasn't been rated. Closing it is remembered for that order (`rider_rating_prompt_dismissals`). A newer delivered order is asked about next.

### 7.11 Cydex Express (sending an item)

Detail: [ORDER_FLOW.md → Cydex Express](ORDER_FLOW.md#cydex-express). A form in four steps:

1. **"Where should the rider collect it?"**: a saved address or the map, with directions.
2. **"Where is it going?"**: drop-off, **Recipient's name**, **Recipient's phone**, **Recipient's email** ("We email them the delivery code to give the rider. You'll see it too.").
3. **"What are you sending?"** ("e.g. A small box of documents. Fragile, keep upright.").
4. **"Delivery and payment"**: delivery mode, coupon, estimated time and price. Before both points are set: "Choose the pickup and drop-off to see the price."

- **Quote:** `express_quote(p_pickup, p_dropoff, p_vehicle_type, p_coupon_code)`. Price = delivery fee + **Service Charge of 15% of the delivery fee**. Same rider check and modes as checkout. Express never gets minimum-order or item promotions.
- **Book:** confirm "Are you sure you want to book this delivery for ₦1,150?". Button "Book and pay ₦X" (card) or "Book and pay ₦X from wallet". `create_express_order(p_pickup, p_dropoff, p_recipient_name, p_recipient_phone, p_recipient_email, p_package_details, p_vehicle_type, p_coupon_code)`. Wallet first: "Delivery booked and paid from your wallet. We're finding you a rider."
- **Once paid it's live:** no vendor step. Timeline: "Your delivery has been booked" → "Payment received. Finding a rider near the pickup point." → "A rider accepted your delivery" → "Rider heading to pickup" → **Rider at pickup point** ("Your rider is here. Ask for their pickup code and hand the item over."; urgent alert **Your rider is here**) → "Your rider has the item and is on the way to the drop-off" → "The rider is at the drop-off" → Delivered.
- **Pickup:** "Handing over your item": the sender taps **Enter pickup code** and types the rider's 4-digit code ("Ask the rider for the 4-digit pickup code in their app. Entering it confirms they are your rider and that they have collected the item."). `sender_confirm_pickup(p_order_id, p_code)`.
- **Delivery:** the recipient is emailed the delivery code; the sender sees it too ("Share this code with Ada…").
- **Cancel:** until a rider accepts; everything goes back to the wallet.
- Shows in Orders as "Cydex Express".

### 7.12 Wallet

- **Available Balance** ("Ready to use"), **Bonus Balance** ("Promotional credits"), **Total Spent** ("Lifetime spending"). From `customer_wallet`.
- **The wallet pays first** at every checkout. Refunds and reward wallet bonuses land in the available balance.
- **Transaction history** with search ("Search transactions...") and tabs: All, **Payments**, **Refunds**, **Bonuses**, **Rewards**. Each shows the amount, type, status (Completed, Pending, Failed, Cancelled), date and a copyable transaction ID. From `customer_transactions`.
- **Virtual Account** card: "Virtual account feature coming soon" (the account exists in the backend but isn't shown to customers yet).
- **Withdrawing** isn't offered to customers yet (the backend supports it; see [17](#17-not-built-hidden-or-coming-soon)).

### 7.13 Rewards (customer)

Menu → **Rewards**. See [10.5](#105-rewards-achievements-and-challenges). Customers have achievements for **orders completed** and **amount spent**.

### 7.14 Profile (customer)

Tabs:
- **Account:** photo, full name, email (read-only), phone. **Account summary** ("Your account activity at a glance": orders delivered since joining, total spent "On your delivered orders, including delivery and service charges", wallet "Refunds land here and pay for your next order first") and **Recent activity** (latest orders and payments, **View all**).
- **Addresses** ("Saved addresses"): list, add, edit, remove (confirm "Remove this address?" with **Keep it** / **Remove**), **Set as default**.
- **Security:** [4.7](#47-security-tab-every-role).
- **Preferences:** theme; email notifications and push notifications ([10.1](#101-notifications)).
- **Referrals:** [10.6](#106-referrals).

---

## 8. Vendor

### 8.1 Dashboard

- **Stats** from `vendor_dashboard_stats()`: Orders, Revenue, Delivered, Rating.
- **Recent orders** ("No orders yet. Orders will appear here once customers place them.").
- **Offers for you** (vendor promotions, "Enter it when you request a rider").
- **Push reminder banner** on every vendor screen until push is on: "Turn on push notifications so you don't miss customer orders". A reminder, never a block.
- **Phone notice** if they have no phone (Accept is disabled until they add one).

### 8.2 Orders list

- Tabs: **All**, **Today**, **New** (paid, waiting to be accepted), **In progress**, **Rider requests**.
- Search ("Search by order number or customer...").
- **Only paid orders appear** (paid or refunded). Unpaid orders are invisible to vendors.
- **Each order:** number, customer, items total, status, time. Labels: **Rider is here** (rider at the store), **WhatsApp order** (a manual log credited to them), "Refunded to customer".
- **Hand to rider** can be done straight from the list ("Ask the rider for their 4-digit pickup code for order #…").
- **New order:** a notification with a longer, urgent sound, and the order appears live.

### 8.3 Order screen

**Shows**
- "Placed on 12 Dec 2026" (or "WhatsApp order, delivered 12 Dec 2026").
- **Order items** with prices, the items total, Cydex commission and **what they'll receive** ("Added to your wallet once the order is delivered." / "Added to your wallet when the order was delivered." / "The customer was refunded, so nothing is credited for this order."). A business-funded discount shows as "Your promotion discount".
- **Delivery information:** the customer's name, phone, delivery address, special instructions.
- **Rider:** once assigned, name and **Contact rider**; "Finding a rider…" until then. "The rider is at your store." when they arrive.
- **Timeline:** Order placed → Accepted by vendor → Marked ready → Rider at your store → Picked up → Delivered.
- **Vendors never see** the customer's delivery fee, Service Charge, total or delivery code.

**Actions**

| Action | Allowed when | Call |
|---|---|---|
| **Accept** | `pending` and paid, phone on profile | `vendor_accept_order(p_order_id)` |
| **Mark ready for pickup** | Accepted, before or after a rider accepts (once) | `vendor_mark_ready(p_order_id)`. Shows **Marked ready**. |
| **Reject**, with a reason ("Reason (shown to the customer), e.g. Out of stock") | `pending`, `accepted` or `ready_for_pickup`, and **no rider yet** | `vendor_reject_order(p_order_id, p_reason)`. The customer is refunded in full. **Keep order** cancels the dialog. |
| **Hand to rider** | Rider assigned, heading over or at the store | Enter the rider's 4-digit pickup code: `vendor_confirm_pickup(p_order_id, p_code)`. Also counts as ready. The order becomes "Out for delivery". |

- When the rider taps **I'm at the vendor**, the vendor gets an urgent **Rider is here** (longer chime, stays on screen).
- Wrong code: "That code is incorrect. Check it and try again." After 5 wrong tries it locks and an admin has to unlock it.

### 8.4 Products

**List:** image, name, price, stock ("Stock: 12" or "Stock not tracked"), an **Available** switch for products without stock tracking, Edit and Delete (confirm "Are you sure you want to delete this product? Customers will no longer see it. This can't be undone."). Search; empty: "No products found. Add your first product to get started."

**Add / edit product** ("Fields marked * are required.")
- **Product name*** (at least 2 characters)
- **Price (₦)*** (positive)
- **Discount:** No discount, **Percentage off (%)** (0–100, under 100) or **Amount off (₦)** (less than the price). Customers pay the discounted price; the vendor pays for it, not Cydex.
- **Description*** (at least 10 characters)
- **Category*** from the product categories of their business category (`product_categories`)
- **Track stock** with **Stock quantity*** ("e.g. 20"), or, without tracking, **Available to order**
- **Product image (optional)**, shrunk on the device, uploaded to `store-images` ("Uploading…")
- Products are written directly to `products` (own rows only).

**Stock rules**
- Stock goes down when an order is **paid**, not when it's placed. At 0 it shows **Out of stock** automatically.
- It goes back up if a paid order is cancelled or rejected.
- Two customers can both check out the last item if neither has paid yet; whoever pays second takes stock to 0 (never negative), and the vendor can reject that order.

### 8.5 Request a Rider (deliveries for their own customers)

Detail: [ORDER_FLOW.md → Request a rider](ORDER_FLOW.md#request-a-rider). The list shows past requests with status ("No rider requests yet. Deliveries you request for your own customers show up here.", **Request a rider**; unpaid ones say "Awaiting payment").

**New rider request:** choose **Single delivery** or **Batch drop-offs**.
- **Each drop-off ("Customer and delivery"):** **Customer name***, **Customer phone***, **Customer email*** ("We email them the delivery code to give the rider."), **Delivery location*** (map), **Directions for the rider (optional)**, **What's being delivered (optional)** ("e.g. 2 plates of jollof rice in a white bag").
- **Saved customers:** "Choose a saved customer (4)" with search ("Search by name, phone or address"); tick **Save this customer** to keep a new one; remove one with a confirmation (`vendor_customers`).
- **Delivery mode and cost:** mode, coupon (single only: "Promotions and coupons apply to single requests, not batches."), delivery fee, **Cydex commission** (10% of the fee), discount, wallet part, **Pay by card**.
- **Single:** `rider_request_quote(p_latitude, p_longitude, p_vehicle_type, p_coupon_code)` then `create_rider_request(...)`.
- **Batch:** 2 to 5 drop-offs ("Add another drop-off"; "A batch can have up to 5 drop-offs"). Each leg is priced from the one before (the first from the store): `batch_quote(p_stops, p_vehicle_type)` then `create_rider_batch(p_stops, p_vehicle_type)`, paid together under one batch number (`BAT-…`). Batches get no promotions.
- **Blocks:** "Set your store location in Settings first." / "This location is more than 7 km from your store, which is further than we deliver." / "Drop-off 3 is more than 7 km from drop-off 2" / no rider free ([7.6](#76-checkout-deliver-to-step) step 6).
- **Payment:** wallet first ("Paid from your wallet. Nearby riders have been notified."), then card for the rest ("Request rider and pay ₦X").

**Request screen**
- Status, the rider once assigned, delivery fee, commission, what was paid from the wallet and by card.
- Unpaid: "Pay ₦X by card to send the request to riders." Paid: "Waiting for a nearby rider to accept…".
- **Delivery code** for the vendor to pass on ("Send this code to Ada…"); the recipient is also emailed it.
- **Hand to rider:** "When the rider arrives, enter the pickup code they give you." / "Your rider is here. Enter the pickup code they give you."
- **Cancel** until a rider accepts: "Cancel this request? Everything you've paid for it goes back to your wallet." (**Keep request**). Batches: "Every drop-off no rider has accepted is cancelled, and what you paid for them goes back to your wallet." (`cancel_rider_request(p_order_id)`, `cancel_rider_batch(p_batch_id)`).
- **Batch panel:** every drop-off with its status; "Open a drop-off for its delivery code to share with that customer." One rider takes the whole batch and one pickup code covers it.
- Requests are kept out of the vendor's sales figures. Customers never see them.

### 8.6 Wallet (vendor)

- **Account balance:** Total balance, **Available for payout**, **Sales (this month)**. From `vendor_wallet`.
- **Your Virtual Account:** account number (with a copy button) and account name. "Receive payments directly to this account".
- **Payment methods:** bank accounts (`vendor_bank_accounts`): **Add bank account** with account name, bank and 10-digit account number.
- **Withdraw / Request payout:** amount, with a breakdown before submitting: the amount, the 1.5% fee and "You'll receive ₦X" ("That's more than your available balance."). **Minimum ₦3,000** ("The smallest amount you can withdraw is ₦3,000"). Needs a bank account ("Please add a bank account first"). Call: the `squad-payout` Edge Function with `{ action: 'request', amount, bank_account_id }`. An admin approves it ([12](#12-money-rules)).
- **Daily earnings:** This week / This month, today's sales, orders per day.
- **Transaction history** ("Recent payments, payouts and refunds"), tabs: All, **Payouts**, **Refunds**, **Rewards**. Each payout shows its status: waiting for approval, sent, failed (money returned) or not approved (money returned).

### 8.7 Rewards (vendor)

Menu → **Rewards**. Vendors have achievements for **orders completed** and **amount sold** ([10.5](#105-rewards-achievements-and-challenges)).

### 8.8 Settings (vendor)

Tabs:
- **Account:** **Store information**: store name, email (read-only), phone ("Customers and riders use it to reach you."), **Store address** (saves on its own), description, **Store logo** ("Square works best. Also used as your profile photo.") and **Store banner (optional)**. The **Verification card** ([5.4](#54-verification-card-after-onboarding)). **Store summary** (active products, orders completed this month, revenue this month) and recent activity.
- **Hours:** opening hours per day and preparation time (`set_vendor_hours`). "Customers can only order while you're open." / "You haven't set your hours yet, so customers can order at any time. Set them below."
- **Ratings:** overall, delivery and product-quality averages and each review ("No ratings yet. Customers can rate you after their orders.").
- **Security:** [4.7](#47-security-tab-every-role).
- **Preferences:** theme, email and push notifications.
- **Referrals:** [10.6](#106-referrals).

---

## 9. Rider

### 9.1 Location and being online

- **Location is required.** A full-screen gate covers every rider screen until location is allowed: "Turn on your location. Riders need location turned on to use Cydex." If blocked: "Location is blocked" with steps to unblock (Site settings → Location; on iPhone also Settings → Privacy & Security → Location Services), **Try again** and **Log out** so nobody gets stuck. It can't be dismissed.
- **A rider is online while the app shares their live location.** There's no on/off switch ("Online while your live location is on").
  - Save it to their `rider_profiles` row: `rider_status: 'available'` and `current_location: { latitude, longitude, accuracy, heading, speed, timestamp, label, updated_at }`.
  - At most every 30 seconds, or sooner after moving more than 50 m (but not more often than every 5 seconds), and at least every 60 seconds while still.
- **Offline when:** the location is more than 2 minutes old, location is turned off, or they log out (the app then sets `rider_status: 'offline'`).
- **Location bar** at the top: "Live · Near Bodija" (place name looked up at most once a minute, after moving about 200 m), "Finding your location…", or "Location is off" with **Turn on**.
- **Idle riders:** a rider showing as available who hasn't taken an order for 30 minutes (admin setting, `rider_idle_minutes`) is set offline. The location bar says so, with **Go online**. Call `rider_app_opened()` when the app opens or comes to the foreground, and from **Go online**; that brings them back.
- **Push reminder banner** until push is on: "Turn on push notifications to hear about orders near you, even when you're offline".
- **Phone notice** on the dashboard and Available Orders if they have no phone.

### 9.2 Dashboard

- Status: "Available for Deliveries" ("Based on your live location").
- **Earnings overview:** Today's earnings, **Pending earnings** ("For 2 deliveries" / "No deliveries in progress"), Deliveries today, **Daily goal progress** (today's deliveries out of their goal).
- **Current delivery** card ("Manage your active deliveries" / "No active deliveries").
- **Available orders** ("Choose your next delivery"; "No available orders at the moment").
- **Recent deliveries** ("Your latest orders and their status"), **See all** to My Deliveries.
- **Earnings overview:** this week and this month, **Withdraw earnings**.

### 9.3 Available orders

**Which orders a rider sees** (the database decides):
- paid, no rider yet, and either **accepted by the vendor** (customer orders, while being prepared or once ready) or **live** (Express and rider requests);
- the pickup within their vehicle type's **see-orders distance** (5 km to start with) of their live location;
- the trip (pickup to drop-off) within how far **their vehicle** goes;
- the customer's **preferred delivery mode** matches their vehicle, or 10 minutes have passed and it's been offered to every mode;
- they're verified.

Relieved orders an admin put back come first. Sorted nearest first.

**Each order card:** vendor (or "Cydex Express" / the vendor for a request), pickup address, drop-off, distance from the rider, **Being prepared, ready about 2:30 PM** (if the vendor hasn't marked it ready), items without prices, and **what they'll earn**. A **batch** shows as one card ("3 drop-offs"); accepting takes them all.

**Search and filters:** "Find Your Next Delivery", "Search by vendor or customer...".

**Order details (before accepting):** "Review all details before accepting this delivery":
- **Pickup:** the vendor's name, full store address and phone ("Vendor phone not available").
- **Delivery:** the customer's address and directions, **Distance**, **Estimated delivery**.
- **Customer information:** name, email, phone.
- **Order items** (no prices), **Special instructions**.
- **Earnings summary:** delivery fee, Cydex commission, "You'll receive".

**Accept:** `rider_accept_order(p_order_id)`. Refused if they already have an active delivery, have no phone, aren't verified, someone else took it, or their vehicle doesn't cover the trip.

**"Order nearby" alerts** arrive as urgent notifications (longer sound), including to riders who are offline (from where they last were, or their home address), at most once every 10 minutes per rider.

### 9.4 Delivery Tips

Available Orders and Current Deliveries show short tips ("Optimize your route", "Proactive communication", "Longer trips pay more", "Verify pickup details", "Keep items secure", "Communicate proactively"). Static content.

### 9.5 Current delivery

The rider's one active delivery (a batch counts as one). Steps:

| Step | Rider sees | Button / call |
|---|---|---|
| **Accepted** | Pickup name, full address, directions, tap-to-call phone, and "The vendor has marked it ready" or "The vendor is still preparing it". Their **pickup code** ("Give this code to the vendor when you collect the order." / Express: "Give this code to the sender when you collect the item. They enter it in their app."). | **Head to vendor** (Express: **Head to pickup**): `rider_start_pickup(p_order_id)` |
| **Heading to pickup** | "They've been told you're on the way to collect it" | **I'm at the vendor** (Express: **I'm at the pickup point**): `rider_at_vendor(p_order_id)` |
| **At the vendor** | "The vendor knows you're here" / "The sender knows you're here". "At the pickup point, check the item, then give the sender your pickup code. The delivery moves to "Out for delivery" once they enter it." | Show the pickup code. The vendor or sender enters it. |
| **Out for delivery** | Drop-off address, directions, the customer's phone, **Navigate** | **I've arrived** (optional): `rider_mark_arrived(p_order_id)`. "They've been told you're around". |
| **Hand over** | | **Complete delivery**: enter the customer's 4-digit delivery code: `rider_confirm_delivery(p_order_id, p_code)`. "Delivered! Your earning has been added to your wallet." |

- The pickup and "at the vendor" steps can be skipped: if the vendor enters the pickup code first, it goes straight to out for delivery. I've arrived is optional.
- **Batches:** "Drop-off 2 of 3". One pickup code for the batch; each drop-off has its own delivery code. "I'm at the vendor" moves the whole batch.
- **Wrong codes** change nothing ("That code is incorrect. Check it and try again."). After 5 wrong tries the code locks and an admin unlocks it.
- **Each delivery shows:** items, "Your earning: ₦850", special instructions.
- **Challenges** at the top of Current Deliveries: running daily and weekly challenges with progress ("Complete them before they reset to earn the reward."). Hidden when there are none. Refreshed after each delivery.
- Empty: "No Active Deliveries. You don't have any deliveries in progress right now."
- **Paid on delivery:** 85% of the delivery fee goes into the wallet straight away (more with a rider commission promotion).

### 9.6 My Deliveries (history)

Every order the rider has taken, newest first, paged: number, status, **WhatsApp order** label for credited manual logs, the vendor (or pickup name), the drop-off, the date and what they earned. Empty: "No deliveries yet. All the orders you take will show here". Tapping opens the delivery's page: pickup, delivery, items to collect ("A package from the vendor", "An item from the sender", "A WhatsApp order, logged by Cydex after delivery"), and **Your earning**; for completed ones "Delivery completed. Your earning has been added to your wallet."

### 9.7 Earnings

- **Available** with **Request withdrawal**, and **Export**.
- **Withdraw:** amount with the fee breakdown ("You'll receive ₦X"), minimum ₦3,000, needs a bank account. **Hire-purchase limits** ([10.7](#107-hire-purchase-riders)):
  - an overdue repayment blocks withdrawing: "You have an overdue hire purchase repayment of ₦X. Pay it from Repayments before you withdraw." with **Go to Repayments**;
  - the next repayment stays in the wallet: "You can withdraw up to ₦X. ₦Y stays in your wallet for your next hire purchase repayment."
  - The withdraw button is disabled when nothing can be withdrawn.
- **Deliveries** card: today's deliveries against their **daily delivery goal**.
- **Rating**.
- **Earnings breakdown** (delivery fees) and **Performance** for Today, This week or This month: on-time rate, average delivery time, distance covered ("From 12 completed deliveries" / "No completed deliveries in this period yet.").
- **Wallet balance:** Available balance, **Pending earnings** (for deliveries in progress, until they're delivered), Total balance. From `rider_wallet`.
- **Recent transactions** (`rider_transactions`): delivery earnings, **Bonus** (rewards and referrals), withdrawals ("Withdrawal to bank": "Waiting for approval", "Sent to your bank", "Failed, money returned", "Not approved, money returned"), **Hire purchase repayment** (links to Repayments), "Taken back by Cydex" (a removed WhatsApp credit).

### 9.8 Repayments (riders on a hire-purchase plan)

See [10.7](#107-hire-purchase-riders). Only riders with an active plan see it; anyone else is sent to their dashboard.

### 9.9 Profile (rider)

Tabs:
- **Personal:** photo, full name, email (read-only), phone ("Customers and vendors use it to reach you."), **Address** (home; not used for deliveries), **Current location** ("Updated automatically while you use the app"), **Daily delivery goal** (1–100, 10 to start with: "How many deliveries you aim to complete each day. Track it on your Earnings page."), notification settings, and the **Verification card** (vehicle and documents; changing them sends the account back for review).
- **Banking:** bank accounts ("Where your withdrawals are sent"): add with account name, bank and 10-digit number, set a default. "Your bank details are private". (`rider_bank_details`)
- **Security:** [4.7](#47-security-tab-every-role).
- **Reviews:** rating overview and breakdown, and recent reviews ("No reviews yet. Customers can rate you after each delivery."). Vendors can't see riders' reviews.
- **Achievements:** their rewards and challenges ([10.5](#105-rewards-achievements-and-challenges)).
- **Referrals:** [10.6](#106-referrals).

The profile header shows the rating, deliveries, average delivery time and online status.

---

## 10. Shared features

### 10.1 Notifications

Detail: [NOTIFICATIONS.md](NOTIFICATIONS.md) and [ORDER_FLOW.md → Notifications](ORDER_FLOW.md#notifications).

**In-app** (always on): created by the database in `notifications` (`type`, `title`, `message`, `is_read`, `metadata.order_id`).
- **Notifications screen:** newest first, **Unread** filter, **Mark all as read**. Empty: "You're all caught up" / "No notifications yet. Order updates will show up here." Shows **Allow push notifications** until push is on for this device.
- **Unread badge** on the menu and the bell, capped at "9+". Subscribe to Realtime inserts on `notifications` filtered by `user_id`.
- **While the app is open,** a new notification pops up with a short chime.
- **Tapping one** opens: the order; "Order nearby" opens Available Orders; hire-purchase notices open Repayments; rewards open Rewards (riders: Achievements); referral rewards open the wallet (riders: Earnings).
- **App icon badge:** the unread count, capped at 9.

**Urgent notifications** (longer chime; on Android a longer vibration and they stay on screen):
- **Customers:** your rider is around; Express: your rider is here at the pickup point.
- **Vendors:** new order; rider is here.
- **Riders:** order nearby; incoming order (someone is about to order and no rider is online); order assigned by an admin.

**What each person is told**

| Event | Customer | Vendor | Rider |
|---|---|---|---|
| Account created | Welcome + email | Welcome + email | Welcome + email |
| Payment confirmed | Payment confirmed + email | New order (urgent) | |
| Vendor accepts | Order accepted ("preparing it, finding a rider") | | Order nearby ("being prepared") |
| Vendor marks ready | – | | Order is ready (their rider), or Order nearby again |
| Express / request live | Finding you a rider | Finding you a rider | Order nearby |
| Rider accepts | Rider assigned | Rider assigned (asks them to mark ready if not) / Rider on the way | |
| Rider heading to pickup | Rider heading to vendor | | |
| Rider at the vendor | Rider at the vendor; Express: Your rider is here (urgent) | Rider is here (urgent) | |
| Picked up | Order on its way | Order picked up | |
| Rider arrived | Your rider is around (urgent) | Rider is around (rider requests) | |
| Preferred mode not taken in 10 min | Finding another rider | Same (requests) | Order nearby (every mode) |
| Delivered | Order delivered | Delivered, with the amount credited | Delivery complete, with the amount |
| Cancelled | Order cancelled | Order cancelled (if it was paid) | |
| Cancelled by Cydex | With the reason | With the reason | Delivery cancelled, with the reason |
| Rejected | Order rejected, with the reason | | |
| Refund | Refund issued + email | | |
| Reward or referral earned | Reward unlocked / Referral reward | Same | Same |
| Withdrawal | | Waiting for approval, sent, failed or rejected | Same |
| Verification decision | | Verified, rejected, suspended, reinstated (+ email) | Same |
| WhatsApp order credited / removed | | Order added to your wallet / Order removed | Earning added / removed |
| Hire purchase | | | Repayment taken, overdue, plan changed |
| Admin broadcast | Announcement and/or email | Same | Same |

**Settings** (`notification_settings`), in Profile → Preferences (vendors: Settings → Preferences; riders: Profile → Personal): "In-app notifications are always on. Choose how else we reach you."
- **Email notifications** (on for new accounts): "Payment confirmations, refunds and account updates." Off: no emails are queued for them.
- **Push notifications on this device** (off to start with): "Get order updates on this device even when Cydex is closed." Saved with `register_push_subscription`, one per device.

### 10.2 Emails

Sent by the backend; the app does nothing. One Cydex template. Sent: welcome, payment confirmed, refund, verification steps, **delivery code** (to the recipient of a rider request or Express delivery, with a short introduction to Cydex), admin **announcements**. Login emails (confirmation, password reset) come from Supabase Auth.

### 10.3 Support chat

Menu → **Support**: "Chat with the Cydex team. You'll get a notification when they reply."

- **Start:** "How can we help? Send a message and someone from the team will pick it up." The first message starts a chat (`support_send_message`).
- **One chat at a time.** Until an admin picks it up: **"Waiting for the team. Someone will pick up your chat soon. You can keep adding details."**
- Once picked up: **"Chatting with Tobi"**: they see the admin's first name only. Messages appear live (`support_chat_messages`), with times.
- **Only the admin can end a chat** ("Chat ended by Tobi"). Ended chats stay under **Your chats** to read back ("Ended 2 days ago"). A message after that starts a new chat ("Send a message to start a new chat"; **Back to your current chat**).
- **Your chats** lists each chat: "Waiting for the team", "With Tobi" or "Ended", with an unread count.
- **Unread count** on Support in the menu (`support_unread_count`); opening a chat marks it read (`support_mark_read`). Support messages are **not notifications**: they don't appear on the Notifications screen or count towards its badge or the app icon.
- **Alerts:** each admin reply (and the chat being picked up or ended) pushes and chimes. The push says "Tobi from Cydex Support"; tapping it opens the chat. A newer message from the same chat replaces the older push. If that chat is already on screen, only the chime plays.
- `my_support_chats` lists their chats.

### 10.4 Promotions, coupons and Offers for you

Detail: [ORDER_FLOW.md → Promotions and coupons](ORDER_FLOW.md#promotions-and-coupons). The app only **shows** promotions; quotes and orders apply them in the database.

| For | Takes money off |
|---|---|
| **Customers** | The Service Charge, the delivery fee (orders and Express), or the items of one business |
| **Vendors** | Request Rider (the delivery fee or its commission), or the commission on their sales |
| **Riders** | The commission on their deliveries, so they keep more ("Applied when you accept a delivery") |
| **Everyone** | Any of these, for whoever it applies to |

- **Automatic** promotions apply by themselves; **coupons** need the code.
- **One discount per order** on what someone pays: a valid coupon first, otherwise whichever saves the most. A commission promotion for the vendor or rider can apply on top.
- **Limits (optional):** only the first N people; N uses per person. A **use** is a paid order that isn't cancelled; an unpaid order holds a use for 30 minutes; cancelling gives it back. Messages: "This coupon has been fully claimed", "You've already used this coupon as many times as it allows".
- **Minimum order** (customer promotions): the items, after product discounts and before fees, must reach it. "This coupon is for orders of ₦5,000 or more. Add ₦1,200 more to use it."
- **Email domains:** some promotions are only for emails ending in given domains ("That coupon is only for @ui.edu.ng email addresses"); others don't see them.
- **Vendor partnerships:** some customer promotions only work at chosen partner vendors (on the delivery fee or Service Charge); the offer lists the vendors' names.
- **Conditions:** a maximum distance, particular delivery modes, start and end dates.
- **Who pays:** Cydex, or the business (items only). A business-funded discount comes off the vendor's payout ("Your promotion discount").
- **Commission promotions** have no code. A vendor's is fixed when the order is placed; a rider's when they accept.
- Batches of rider requests get no promotions.
- **Offers for you** (home or dashboard of every role, `my_promotions`): every promotion they can still use, including personal ones won as rewards; coupons with their code and a copy button; the hint for where to use it ("Enter it at checkout", "Enter it when you request a rider", "Applied automatically", "Applied when you accept a delivery"); uses and places left; the end date. Admins can hide a promotion from this list; it still works with the code.

### 10.5 Rewards: achievements and challenges

Customers and vendors: **Rewards** in the menu. Riders: **Profile → Achievements**, and running challenges at the top of **Current Deliveries**.

**Kinds**
- **Achievement:** earned once.
- **Daily challenge** and **Weekly challenge** (riders only): progress starts again each day, or each Monday, at midnight Nigerian time; earned once per day or week.

**What can be counted**

| For | Counts | Measured as |
|---|---|---|
| Customers | Orders completed | Delivered orders and Express deliveries |
| Customers | Amount spent | What they paid on delivered orders, after discounts |
| Vendors | Orders completed | Their delivered customer orders |
| Vendors | Amount sold | Items total of delivered orders |
| Riders | Deliveries completed | Delivered orders (not manual WhatsApp logs) |
| Riders | Distance covered | km of delivered orders (not manual logs) |
| Riders | Time online | Hours with the status available |
| Riders | New fastest delivery | Pickup-to-drop-off time on trips of at least the set distance. Earned every time they beat their own best. Their first such trip after the reward starts sets the time to beat ("Your first delivery of 2 km or more sets the time to beat." / "Time to beat: 14 min"). |

**Rules**
- Progress counts from the reward's start date, and only within its dates.
- Checked when an order is delivered, when a rider goes offline, and every 10 minutes for riders online.
- **Reward:** a **wallet bonus** (into the available balance, shown as **Reward** for customers and vendors, **Bonus** for riders; withdrawable for vendors and riders; customers spend it first at checkout) or a **discount offer** (a personal promotion for a number of orders and days, applied automatically and listed under Offers for you).
- The user is notified "Reward unlocked: …".

**Screen** (`my_rewards`, `my_reward_history`)
- Each reward: icon and colour (set by the admin), title, write-up (or the goal: "Complete 10 orders"), the reward, a **progress bar** (e.g. 6 of 10), when it ends or resets ("Progress starts again each day or week."). "Reach the goal to unlock the reward. Wallet bonuses go straight to your wallet."
- **Earned:** "Everything you've unlocked, newest first." with the date ("Earned 3 Dec 2026").
- Empty: "When Cydex sets new ones, you'll see them here with your progress."

### 10.6 Referrals

On the **Referrals** tab of Profile (vendors: Settings).

- **Shows:** their code (`profiles.referral_code`, like `CX7KQ2MP`) and a **sign-up link** (`/auth?ref=CODE&role=…`), each with a copy button (and share on mobile); what they earn and the goal for their kind of account. If paused: "Referral rewards are paused right now. You can still share your code."
- **"Were you referred?":** someone who didn't enter a code at sign-up can add one (`apply_referral_code`) until their first order, delivery or sale ("Referral code added").
- `my_referrals` returns their code, the programme and whether they can still add a code.

| Account | Referrer gets | Once the new account has |
|---|---|---|
| Customers | ₦500 | 2 delivered orders (orders or Express) |
| Riders | ₦1,000 | made 2 deliveries (manual logs don't count) |
| Vendors | ₦1,000 | made 5 sales, or had 3 rider requests delivered |

- Amounts and goals are set by the admin and can be paused.
- **A code only works for the same kind of account.** Each person can be referred once, never with their own code.
- **Paid** when an order is delivered and the goal is reached: into the referrer's wallet, described "Referral reward: Ada joined with your code" (**Reward** for customers and vendors, **Bonus** for riders), with a notification.
- Users don't see a list of who they referred; each reward shows in their wallet history.

### 10.7 Hire purchase (riders)

A plan an admin sets up for a rider (for example an electric bike or a phone), repaid from the rider's wallet. Detail: [ADMIN.md → Hire-purchase](ADMIN.md#hire-purchase).

**How a plan is made (admin side, for context)**
- Purpose ("Electric bike", shown to the rider), amount, interest rate, interest type, **repayment frequency** (monthly, weekly or daily), number of instalments, first repayment date and an optional note (the rider sees it).
- **Flat interest:** the rate is charged once on the amount, and the total is split into equal instalments (₦500,000 at 20% = ₦600,000 = 10 monthly instalments of ₦60,000).
- **Reducing balance:** the rate is charged every period on the principal still owed, so instalments are equal but carry more interest early on.
- The last instalment takes any rounding.

**Automatic repayments**
- Every 15 minutes, each instalment that's due is taken from the wallet, **only when the wallet holds all of it**.
- If it doesn't: the instalment is **Overdue**, the rider is told once, and it's taken as soon as the wallet has enough. Later instalments wait behind it.
- Each deduction shows in Earnings transactions as **Hire purchase repayment** ("Hire purchase: Electric bike (instalment 3 of 12)") with a notification.
- A WhatsApp earning credited by an admin can also go to an overdue instalment.

**Withdrawals while on a plan**
- With an **overdue** repayment: no withdrawals until it's paid.
- Otherwise the **next** repayment of each active plan stays in the wallet; they can withdraw the rest.
- `request_payout` refuses anything more. `my_hire_purchases` returns `withdrawal_hold` (`overdue_amount`, `reserved`) for the Earnings screen.

**Repayments screen** ("Your hire purchase plans. Repayments are taken from your wallet when they're due.")
- Wallet balance at the top.
- **Each plan:** purpose, total to repay, paid, what's left, instalments paid (e.g. 3 of 12), the next repayment (date and amount), any overdue amount, the note, and the **full schedule**: each instalment's due date, principal, interest, amount, status (paid, due, overdue, upcoming) and how it was paid (wallet, outside the app with a reference, or paid off).
- **Repay now:** pays the next instalment from the wallet, early or overdue: "Pay ₦60,000 now? Instalment 4 of 12, due 31 Jan." `pay_hire_purchase_instalment`.
- **Pay off:** pays the plan off from the wallet: "Pay off your plan for ₦X? This pays off your "Electric bike" plan from your wallet. You only pay the principal that's left…" Instalments already due are paid in full; for the rest only the principal, no more interest. `pay_off_hire_purchase`. "Plan paid off. Congratulations!"
- Progress counts interest waived by paying off as settled, so a paid-off plan shows 100%.
- A plan closes by itself once everything is paid. With no active plan left, Repayments leaves the menu.
- An admin can also mark an instalment paid outside the app, record a payoff, or cancel the plan with a reason (nothing more is taken; paid instalments stay paid). The rider is notified of each.

### 10.8 Handover codes

| Code | Shown to (gives it) | Entered by | Moves the order to |
|---|---|---|---|
| **Pickup code** | The rider, once they accept | The vendor (**Hand to rider**) or the Express sender (**Enter pickup code**) | Out for delivery |
| **Delivery code** | The customer (Express: the sender, and the recipient by email; rider requests: the vendor, and the recipient by email), once the vendor accepts or the delivery goes live | The rider (**Complete delivery**) | Delivered |

- 4 digits, created when the vendor accepts (or when an Express delivery or request is paid). Read from `order_handover_codes`; the database only returns each code to the person meant to give it.
- A wrong code changes nothing. **5 wrong tries** locks it; an admin unlocks it.
- An admin reassigning or relieving a rider replaces the pickup code.
- Once used, the code card says the handover was confirmed ("The vendor confirmed the pickup." / "Your rider confirmed the delivery.").

### 10.9 Payments (Squad)

1. Call the `squad-checkout` Edge Function with `{ action: 'initiate', order_number }` (an order number, or a batch number for vendor batches). It charges only what the wallet didn't cover and returns `{ checkout_url }`.
2. Open `checkout_url`: Squad's page for card, bank transfer or USSD ("Taking you to Squad...").
3. After paying, Squad returns to the confirmation screen, which calls `squad-checkout` `{ action: 'verify', transaction_ref }`. Squad's webhook also confirms the payment on its own, even if the user never comes back.
4. Watch the order's `payment_status` become `paid` (Realtime on `orders`).

The order is only marked paid if the amount matches the order total exactly. A payment that lands after the order was cancelled is refunded to the wallet. No Squad key is ever in the app.

### 10.10 Photos and uploads

- Every photo is shrunk **on the device** before upload: longest side 1200 px for products, 1600 px for banners, 512 px for logos and profile photos, as WebP where possible. Only the file's URL is saved on the row.
- `store-images` (public): store logo and banner, product photos, profile photos.
- `verification-docs` (private: owner and admins only): ID, licence, vehicle photo, registration document.
- The first folder in the path must be the user's own id. Up to 5 MB: images for `store-images`; PDF, PNG, JPG or WebP for `verification-docs`.

---

## 11. Order lifecycle

| Status | Label | Meaning | Moved by |
|---|---|---|---|
| `pending` | Pending | Placed. Waiting for payment, then for the vendor. Unpaid orders are only visible to the customer. | Customer (checkout) |
| `accepted` | Accepted | The vendor is preparing it. Handover codes exist. **Riders are alerted and can accept now.** | Vendor |
| `ready_for_pickup` | Ready for pickup | Only for Express and rider requests (live once paid) and collection orders. Customer delivery orders don't use it: "ready" is recorded as `ready_for_pickup_at` instead. | System / vendor |
| `rider_assigned` | Rider assigned | A rider accepted it, possibly while it's still being prepared | Rider |
| `picking_up` | Rider heading to vendor (Express: heading to pickup) | On the way to the pickup | Rider |
| `at_vendor` | Rider at the vendor (Express: at pickup point) | The rider is at the pickup | Rider |
| `out_for_delivery` | Out for delivery | Pickup code entered | Vendor or Express sender |
| `arrived` | Rider is around | The rider is at the drop-off (optional) | Rider |
| `delivered` | Delivered | Delivery code entered. Vendor and rider are paid. | Rider |
| `cancelled` | Cancelled | Customer before acceptance, unpaid wallet order after 30 minutes, or an admin; refunded | Customer / system / admin |
| `rejected` | Rejected | Vendor refused it before a rider accepted; refunded | Vendor |

```
pending ─► accepted ─► rider_assigned ─► picking_up ─► at_vendor ─► out_for_delivery ─► arrived ─► delivered
   │           │   (the vendor can mark it ready at any point from accepted on;
   │           │    entering the pickup code early jumps straight to out_for_delivery;
   │           │    out_for_delivery can go straight to delivered)
   │           └─► rejected (until a rider accepts)
   └─► cancelled (before the vendor accepts)
```

**Payment status:** `pending`, `paid`, `failed` or `refunded`.

**Order types** (`orders.order_type`):

| Type | What | Who sees it |
|---|---|---|
| `customer` | An order from a vendor in the app ("Direct order") | Customer, vendor, rider |
| `express` | Cydex Express: the customer sends their own item | Customer (sender), rider |
| `rider_request` | A vendor's delivery for their own customer | Vendor, rider |
| `manual` | A WhatsApp order logged by an admin after delivery, already delivered and paid | Only the vendor or rider whose wallet was credited, labelled **WhatsApp order**. Never customers. |

**Who can see what money on an order**

| | Sees | Doesn't see |
|---|---|---|
| Customer | Items, Service Charge, delivery fee, discount, wallet part, total | – |
| Vendor | Items with prices, items total, Cydex commission, what they get | The Service Charge, delivery fee, customer's total, delivery code |
| Rider | Items and quantities, delivery fee, Cydex commission, what they get | Item prices, order total, delivery code |

**Admin interventions the app must handle:** an admin can **relieve** a rider (the order goes back to riders, first in the list; the rider is told why), **reassign** it to another rider (it becomes theirs straight away; everyone is told), **cancel and refund** any open order with a reason ("Cancelled by Cydex"), and **unlock** a locked code.

---

## 12. Money rules

The database works all of these out; the app only shows them. Starting values, all changeable by the admin. Detail: [PRICING_MODEL_IMPLEMENTATION_PLAN.md](PRICING_MODEL_IMPLEMENTATION_PLAN.md), [ORDER_FLOW.md](ORDER_FLOW.md).

| | Rule |
|---|---|
| **Delivery fee** | Straight-line distance × the delivery mode's price per km (₦200 for bicycle to start with) + a ₦500 delivery charge. No minimum fare. Example: 2.4 km by bicycle = ₦480 + ₦500 = ₦980. |
| **Service Charge** | 15% of the items (orders) or of the delivery fee (Cydex Express) |
| **Vendor's share** | Items total (after product discounts) − 10% commission, less any business-funded promotion. Partner vendors can have their own rate. |
| **Rider-request price** | Delivery fee + 10% commission, paid by the vendor (partner vendors can have their own rate) |
| **Rider's share** | 85% of the whole delivery fee, or more with a rider commission promotion |
| **When people are paid** | On delivery, into the wallet's available balance |
| **Paying** | Wallet first, then card or transfer for the rest. An unfinished card payment releases the wallet part after 30 minutes. |
| **Refunds** | Everything paid (wallet and card) goes back to the wallet |
| **Withdrawals** | 1.5% fee taken from the amount sent; minimum ₦3,000 for vendors and riders; every withdrawal approved by an admin; failed or rejected withdrawals return the full amount. Riders on hire purchase are limited ([10.7](#107-hire-purchase-riders)). |
| **Rewards and referrals** | Wallet bonuses into the available balance |
| **Wallet balances** | Only the database changes them. Users can read their wallet, never write it. |

**Withdrawal flow:** request (the money leaves the wallet, status **pending**, "Waiting for approval") → an admin approves (paid by manual bank transfer or by Squad) or rejects with a reason → **Paid** ("Sent to your bank"), **Failed** (money returned) or **Not approved** (money returned). Each step notifies them.

Examples:

| Rider request, ₦1,000 delivery fee | |
|---|---|
| Vendor pays | ₦1,100 |
| Rider gets | ₦850 |
| Cydex keeps | ₦250 |

| Cydex Express, ₦1,000 delivery fee | |
|---|---|
| Customer pays | ₦1,150 |
| Rider gets | ₦850 |
| Cydex keeps | ₦300 |

---

## 13. Numbers, limits and timings

Starting values; most are admin settings, so read them from the backend rather than hard-coding where a function exists.

| What | Value |
|---|---|
| Longest trip per delivery mode | 5 km each to start with (per vehicle type) |
| Rider sees orders within / alerted within | 5 km / 5 km of the pickup (per vehicle type) |
| Preferred mode gets the order alone for | 10 minutes, then every mode |
| Unpaid card part before the wallet part is returned | 30 minutes |
| Idle rider set offline after | 30 minutes without an order (`rider_idle_minutes`) |
| Rider location counts as stale after | 2 minutes |
| Rider location saved | every 30 s, or after 50 m (not more often than every 5 s); at least every 60 s |
| "Order nearby" / "Incoming order" alert per rider | at most once every 10 minutes |
| Looking for a rider at checkout | up to 1 minute, checking every 10 seconds |
| Handover code | 4 digits, locked after 5 wrong tries |
| Batch drop-offs | 2 to 5 |
| Minimum withdrawal | ₦3,000 (`min_payout_amount`); customers have no minimum |
| Withdrawal fee | 1.5% |
| Sign-up password / new password | at least 6 / at least 8 characters |
| Resend confirmation email | once a minute |
| Upload size | 5 MB |
| Daily delivery goal | 1–100, 10 to start with |
| Delivery ETA | from the last 90 days of deliveries per mode, rounded up to 5 minutes; until 5 deliveries, the mode's average speed |
| Rewards checked for online riders | every 10 minutes |
| Hire-purchase collection | every 15 minutes |
| Badge cap | "9+" in the app, 9 on the icon |
| Popular vendors | most paid orders in the last 30 days |
| App open | a gap of 30 minutes starts a new one |

---

## 14. Backend reference

### Database functions the app calls

Exact arguments: `src/integrations/supabase/types.ts`.

| Area | Functions |
|---|---|
| Account | `ensure_my_wallet`, `check_referral_code`, `register_push_subscription`, `track_app_open` |
| Onboarding | `submit_vendor_onboarding`, `submit_rider_onboarding`, `set_vendor_hours`, `vendor_business_categories` |
| Browsing | `vendor_cards_near_address`, `vendor_storefront`, `vendor_hours_info`, `delivery_eta`, `default_vehicle_type`, `get_vendor_average_rating`, `my_promotions` |
| Ordering | `checkout_quote`, `place_order`, `customer_cancel_order`, `rider_rating_prompt`, `call_riders_online` |
| Cydex Express | `express_quote`, `create_express_order`, `sender_confirm_pickup` |
| Vendor orders | `vendor_accept_order`, `vendor_mark_ready`, `vendor_reject_order`, `vendor_confirm_pickup`, `vendor_dashboard_stats` |
| Rider requests | `rider_request_quote`, `create_rider_request`, `cancel_rider_request`, `batch_quote`, `create_rider_batch`, `cancel_rider_batch` |
| Riders | `rider_accept_order`, `rider_start_pickup`, `rider_at_vendor`, `rider_mark_arrived`, `rider_confirm_delivery`, `rider_app_opened`, `rider_idle_minutes` |
| Rewards and referrals | `my_rewards`, `my_reward_history`, `my_referrals`, `apply_referral_code` |
| Hire purchase | `my_hire_purchases`, `pay_hire_purchase_instalment`, `pay_off_hire_purchase` |
| Support | `my_support_chats`, `support_chat_messages`, `support_send_message`, `support_mark_read`, `support_unread_count` |
| Withdrawals | `min_payout_amount`, `payout_method` (`request_payout` is called by the `squad-payout` function) |
| Website | `submit_contact_message`, `subscribe_newsletter` |

### Edge Functions

| Function | Called with | Purpose |
|---|---|---|
| `squad-checkout` | `{ action: 'initiate', order_number }` → `{ checkout_url }`; `{ action: 'verify', transaction_ref }` → `{ status }` | Card and transfer payments |
| `squad-payout` | `{ action: 'request', amount, bank_account_id }` | Withdrawals |
| `squad-virtual-account` | `{}` | Creates the user's virtual account, once |

All need the user signed in (the client sends the session).

### Tables the app reads or writes directly

| Purpose | Tables |
|---|---|
| Profile and settings | `profiles`, `notification_settings`, `push_subscriptions`, `verifications`, `vendor_settings` |
| Addresses | `addresses` |
| Catalogue | `products`, `product_categories`, `business_categories`, `vehicle_types`, `vendor_hours` |
| Orders | `orders`, `order_items`, `deliveries`, `order_handover_codes`, `rider_request_batches`, `payment_holds`, `settlements` |
| Notifications | `notifications` |
| Money | `customer_wallet`, `vendor_wallet`, `rider_wallet`, `customer_transactions`, `vendor_transactions`, `rider_transactions`, `rider_earnings`, `vendor_payout_requests`, `rider_payout_requests`, `vendor_bank_accounts`, `rider_bank_details`, `virtual_accounts`, `pricing_config` |
| Vendor customers | `vendor_customers` |
| Ratings | `vendor_ratings`, `rider_ratings`, `rider_rating_prompt_dismissals` |
| Referrals | `referral_programs` |

Order status, prices and money columns can't be written directly; they only change through the functions above.

### Realtime subscriptions

| Subscribe to | Filter | For |
|---|---|---|
| `notifications` inserts | `user_id=eq.<user id>` | Live notifications and the unread badge |
| `orders` changes | `id=eq.<order id>` (one order), `customer_id=eq.<user id>` (customer list), `vendor_id=eq.<user id>` (vendor's orders, new orders) | Live order status and lists |
| `support_messages` inserts | `user_id=eq.<user id>` | Live chat and the Support badge |
| `products` changes | `vendor_id=eq.<vendor id>` | Live stock and availability on a store page |
| `deliveries`, `rider_earnings` changes | the rider's own | Live current delivery and earnings |

### Runs on the server (nothing for the app to do)

- Riders set offline when stale or idle.
- Orders offered to every mode after 10 minutes (`widen-preferred-orders`, every minute).
- Unpaid wallet orders released after 30 minutes (every 5 minutes).
- Withdrawal status checks (every 10 minutes).
- Hire-purchase repayments (every 15 minutes).
- Rewards for online riders (every 10 minutes).
- Scheduled and repeating broadcasts (every minute).
- Sending queued emails (every minute).
- Push notifications (`send-push`, on every new notification and support message).

---

## 15. What a native app must do differently

| Area | Web app today | What a native app needs |
|---|---|---|
| **Push notifications** | Web Push (VAPID) through `send-push`; subscriptions in `push_subscriptions` | Native push: FCM (Android) and APNs (iOS), or Expo / OneSignal. **Backend work:** store device tokens, and have `send-push` send to them as well as Web Push (for notifications and support messages). |
| **Urgent sounds** | A longer chime while the app is open; when closed, the phone's own sound | Native apps can use **custom sounds** and notification channels: an urgent channel (new order, rider is here, order nearby, incoming order, rider is around) and a normal one. |
| **Email links** (confirmation, password reset, set password) | Open `https://<site>/auth?confirmed=1` and `https://<site>/auth/set-password` | Universal Links (iOS) / App Links (Android), or a custom scheme. Add them to Supabase → Authentication → URL Configuration → Redirect URLs and pass them as `emailRedirectTo` / `redirectTo`. |
| **Referral links** | `https://<site>/auth?ref=CODE&role=…` | Open Sign up in the app with the code filled in. |
| **Payment return** | Squad redirects back to the page the payment started from | Open `checkout_url` in an in-app browser. **Backend work:** `squad-checkout` takes the return address from the request's origin or `APP_URL`; it needs to accept the app's link. Until then the webhook still confirms payments, so the app can close the browser and watch `payment_status`. |
| **Rider location** | Only while the app is open and in the foreground | **Background location** (permission and an OS background mode) so riders stay online and alerts reach them. |
| **App opens** | `track_app_open` on start, foreground and every few minutes | The same, from the app lifecycle events. |
| **Install banner, offline page, service worker** | Web only | Not needed. Show a native "You're offline" state with **Try again**. |
| **Uploads** | File picker, shrunk in the browser | Camera and photo library, shrunk on the device to the same sizes, to the same buckets and paths. |
| **App icon badge** | Set from the unread count | The native badge API, capped at 9. |
| **Maps** | Google Maps JavaScript and Places API (New) | Google Maps SDK for iOS and Android, and Places. Restrict the key to the app's bundle id and package name. **Navigate** should open the phone's maps app at the coordinates. |
| **Calls** | `tel:` links | The phone's dialer. |
| **Share** | Copy buttons | The native share sheet for referral links and codes. |

---

## 16. Admin (web only) and how it affects the app

Admin stays on the web app (`/admin`). Every admin action is logged and needs a confirmation (and a reason when it affects someone). What admins can do that changes what app users see:

| Admin page | Effect in the app |
|---|---|
| **Orders** | Relieve or reassign a rider, cancel and refund, unlock codes, **log WhatsApp orders** (credited vendors and riders see them) |
| **Money** | Approve or reject withdrawals (manual bank transfer or Squad) |
| **Users** | Suspend or reinstate customers, edit names and phones, **register vendors and riders** |
| **Verifications** | Verify, reject (with a reason), suspend, reinstate; business and product categories |
| **Reviews** | Hide abusive reviews (they stop counting in averages) |
| **Pricing** | Delivery charge, Service Charge, commissions, rider share |
| **Riders & vehicles** | Vehicle types: price per km, longest trip, see and alert distances, what riders must give, the name customers see, active; idle minutes |
| **Promotions** | Promotions, coupons, vendor partnerships |
| **Rewards** | Achievements, challenges, referral programmes |
| **Hire-purchase** | Plans, marking instalments paid, payoffs, cancelling |
| **Broadcasts** | Announcements as notifications and/or emails, to chosen roles, everywhere or near a place, now, later or repeating |
| **Support** | Answers chats |

Admins also have Overview, Metrics, Messages (website contact form), Emails, Notifications and the Activity log. See [ADMIN.md](ADMIN.md).

---

## 17. Not built, hidden or coming soon

Keep these out of the design unless they're being built, or show them the same way the web app does:

| Item | Today |
|---|---|
| **Recycling** (customers and vendors) | Built as a page but hidden from the menus and routes. Not part of the app. |
| **Waitlist** page | Old, not linked anywhere. Not part of the app. |
| **Customer virtual account** | Exists in the backend; the wallet shows "Virtual account feature coming soon". Vendors do see theirs. |
| **Customer withdrawals** | Supported by the backend (`customer_bank_accounts`, `squad-payout`, no minimum) but no screen yet. |
| **Collection orders** (customer picks up, no rider) | Supported by the database (`delivery_type = 'pickup'`), not offered at checkout. |
| **Schedule a delivery for later** | Not built (planned). |
| **Wallet top-up** | Not built (planned). |
| **Two-factor authentication** | "Coming soon", switched off. |
| **Messages in the mobile top bar** | "Coming soon". Support chat is the way to reach the team. |
| **Eco-vehicle bonus and carbon savings** | Planned: vehicle confirmation at pickup and drop-off, then an eco bonus and carbon points. Not built. |
| **Vendors entering their own WhatsApp orders, vendor subscriptions, automatic rider assignment** | Planned ([APP_TODO.md](APP_TODO.md)). |
| **Live map of the rider for customers** | Not built: customers see status, the rider's name and a call button, not their position. |
