# Order Flow

How an order moves from checkout to delivery: the statuses, who can change them, the handover codes, refunds, and the notifications each step sends. As of December 2026.

Everything here is enforced in the database. It started in migration [`20260930000000_order_flow.sql`](../supabase/migrations/20260930000000_order_flow.sql); the October 2026 update (delivery modes, the new delivery fee, opening hours, Cydex Express, batches, promotions, wallet-first payment, "Rider is around") is in the `20261013…` and `20261014…` migrations, each linked from its section below. Manual logs of WhatsApp orders (December 2026) are in [Manual orders](#manual-orders-whatsapp). The December 2026 flow change (riders alerted when the vendor accepts, "Rider at the vendor", "ready" no longer a customer step) is in migration [`20261205500000_new_order_flow.sql`](../supabase/migrations/20261205500000_new_order_flow.sql). The app calls one database function per step ([`src/services/orderActions.ts`](../src/services/orderActions.ts)); nobody can write `orders.status`, `payment_status` or `rider_id` directly except admins.

## Statuses

The same status names are used for customers, vendors and riders. Each screen just shows the part that matters to that person.

| # | Status | Label in the app | What it means | Who moves it here |
|---|---|---|---|---|
| 1 | `pending` | Pending | Order placed. Until it's paid, only the customer can see it. | Customer (checkout) |
| 2 | `accepted` | Accepted | The vendor has accepted the paid order and is preparing it. **Both handover codes are created now**, and **riders are alerted now**: those whose vehicle covers the trip are notified (in the app and by push) if they're within their vehicle type's alert distance of the pickup: online riders from their live location, and offline riders from where they last were (or their saved address), at most once every 10 minutes, telling them to go online to accept. It appears in Available Orders for those within its see-orders distance (both 5 km to start with), marked **Being prepared**. | Vendor |
| – | *(ready)* | Not shown to customers | The vendor taps **Mark Ready for Pickup** once it's prepared. This is no longer a status for delivery orders: it records `ready_for_pickup_at` and tells the rider (**Order is ready**), or re-alerts nearby riders if none has accepted yet. The vendor can do it before or after a rider accepts. Handing the order over also counts as ready. | Vendor |
| 3 | `rider_assigned` | Rider assigned | A rider has accepted it (possibly while the vendor is still preparing it). The vendor is told a rider is coming. | Rider |
| 4 | `picking_up` | Rider heading to vendor | The rider is on the way to the vendor. | Rider |
| 5 | `at_vendor` | Rider at the vendor | The rider tapped **I'm at the vendor**. The vendor gets an urgent notification (**Rider is here**) and the customer is told. | Rider |
| 6 | `out_for_delivery` | Out for delivery | The vendor handed it over, confirmed with the rider's **pickup code**. | Vendor (with code) |
| 7 | `arrived` | Rider is around | The rider tapped **I've arrived**. The customer gets a notification and a push telling them to meet the rider and share their delivery code. Optional: a rider can complete the delivery without it. | Rider |
| 8 | `delivered` | Delivered | The rider handed it over, confirmed with the customer's **delivery code**. The vendor and rider are paid now. | Rider (with code) |
| – | `cancelled` | Cancelled | Cancelled by the customer before the vendor accepted. | Customer |
| – | `rejected` | Rejected | Rejected by the vendor before a rider accepted. | Vendor |

```
pending ─► accepted ─► rider_assigned ─► picking_up ─► at_vendor ─► out_for_delivery ─► arrived ─► delivered
   │           │        (any step before out_for_delivery can go straight to it if the vendor
   │           │         enters the pickup code first; out_for_delivery can go straight to delivered;
   │           │         the vendor marks it ready at any point from accepted on)
   │           └─► rejected (until a rider accepts)
   └─► cancelled
```

What the customer's tracking shows: Order placed → Payment confirmed → Vendor accepted → Rider assigned → Rider heading to vendor → Rider at the vendor → Out for delivery → Rider is around → Delivered.

`ready_for_pickup` is still a status, but only for:
- **Cydex Express** and **rider requests**: they go live (riders alerted) at `ready_for_pickup` once paid, as there's no vendor preparing anything. They then follow the same steps from `rider_assigned`, including `at_vendor` ("Rider at pickup point" for Express).
- **Collection orders** (`delivery_type` `pickup`, no rider): accepted → `ready_for_pickup` when the vendor marks it ready, and the customer is told to come for it.
- Customer orders that were already `ready_for_pickup` when the change went live.

Old status names (`processing`, `ready`, `picked_up`, `delivering`, `completed`) were converted by the migration and are no longer allowed.

### Payment status

| `payment_status` | Meaning |
|---|---|
| `pending` | Not paid yet |
| `paid` | Squad confirmed the payment. The vendor can now see and accept the order. |
| `failed` | Payment failed; the customer can try again |
| `refunded` | Cancelled or rejected after payment; the total went back to the customer's wallet |

Vendors only see orders whose payment is `paid` or `refunded`. Unpaid orders stay invisible to them.

## Who can do what, and when

| Action | Who | Allowed when | Function |
|---|---|---|---|
| Accept | Vendor | `pending` and paid, and the vendor has a **phone number** on their profile | `vendor_accept_order` |
| Mark ready | Vendor | Delivery orders: `accepted`, `rider_assigned`, `picking_up` or `at_vendor`, once (the status doesn't change). Collection orders: `accepted` | `vendor_mark_ready` |
| Reject (with an optional reason) | Vendor | `pending`, `accepted` or `ready_for_pickup`, and **no rider yet** | `vendor_reject_order` |
| Cancel | Customer | `pending` only (before the vendor accepts) | `customer_cancel_order` |
| Accept delivery | Rider | `accepted` (customer orders, while being prepared or once ready) or `ready_for_pickup` (Express, rider requests), paid, no rider yet, pickup within the rider's vehicle type's see-orders distance (5 km to start with), the trip within how far the rider's vehicle goes, the rider has **no other active delivery**, and has a **phone number** on their profile | `rider_accept_order` |
| Head to vendor | Rider | `rider_assigned` | `rider_start_pickup` |
| I'm at the vendor | Rider | `rider_assigned` or `picking_up` (a whole batch moves together) | `rider_at_vendor` |
| Confirm pickup (enter the rider's code) | Vendor | `rider_assigned`, `picking_up` or `at_vendor` | `vendor_confirm_pickup` |
| I've arrived | Rider | `out_for_delivery` | `rider_mark_arrived` |
| Confirm delivery (enter the customer's code) | Rider | `out_for_delivery` or `arrived` | `rider_confirm_delivery` |

**Phone numbers are required** so people can call each other during a delivery:
- **Vendors** without one see a notice on their order screens linking to Settings, and their Accept buttons are disabled (migration [`20260930200000_vendor_phone_required.sql`](../supabase/migrations/20260930200000_vendor_phone_required.sql)).
- **Riders** without one see a notice on the dashboard and Available Orders linking to Profile → Personal, and their Accept buttons are disabled (migration [`20260930300000_rider_phone_required.sql`](../supabase/migrations/20260930300000_rider_phone_required.sql)).
- **Customers** see their rider's name, what they're doing and a **Call** button once a rider accepts, just below their delivery code.

What the rider sees:
- **Before accepting** (order details pop-up from Available Orders): the vendor's name, full store address and phone; the customer's full delivery address with any directions; the items without prices; and their earnings (delivery fee, Cydex's cut, what they'll receive).
- **With the pickup code** (Current Deliveries, the dashboard and the order page): the vendor's name, full store address, directions and a tap-to-call phone number, and whether the vendor has marked it ready or is still preparing it.

Each function checks that the order belongs to the caller. If a step isn't allowed, it fails with a plain message such as "Orders can only be cancelled before the vendor accepts them", which the app shows as-is.

## Checkout

Migration [`20261013100000_ordering.sql`](../supabase/migrations/20261013100000_ordering.sql). Cart → **Deliver to** (the step before payment) → payment.

- **The cart never opens by itself.** The order page always starts on the vendor list. While there's something in the cart, a large **Go to cart (₦6,600)** button stays at the bottom of the screen with the items total.
- **The Deliver to step** shows, for the chosen address: the preferred delivery mode, the estimated delivery time, a coupon field, the price, and how it will be paid. One database function, `checkout_quote`, works all of it out; `place_order` prices the real order the same way.
- **Blocked before payment** when:
  - **No rider is free** within range of the store: "Our service is currently unavailable because all our riders are busy at the moment. Please check again later." Before showing this, the app first sends every verified rider who isn't online an **Incoming order** notification and push ("Go online in Cydex now to take it"; migration [`20261112000000_call_riders_online.sql`](../supabase/migrations/20261112000000_call_riders_online.sql)). It then shows "Looking for a rider near you…" for up to a minute, checking again every 10 seconds. If a rider comes online in range, checkout carries on; otherwise the message appears. Each rider gets this alert at most once every 10 minutes. The same happens in Cydex Express and Request a Rider.
  - **The vendor is closed** (see [Opening hours](#opening-hours-and-preparation-time)).
  - The vendor is too far away for any delivery mode (see [How far each mode goes](#how-far-each-mode-goes)), or has no store location.

### Delivery fee

**Delivery fee = distance × the delivery mode's price per km + the delivery charge (₦500).** There's no minimum fare any more.

- Each vehicle type has its own price per km, set in **Admin → Riders & vehicles**. The ₦500 charge is set in **Admin → Pricing**.
- Example: 2.4 km by bicycle at ₦200 per km = ₦480 + ₦500 = **₦980**.
- The rider's share (85%) is of the whole fee, including the charge.

**Distance is a straight line** between the two points (pickup and drop-off), for every priced trip. Road distance from Google's Routes API was tried in October 2026 and removed because each lookup cost too much.

### How far each mode goes

Migration [`20261014000000_delivery_distances.sql`](../supabase/migrations/20261014000000_delivery_distances.sql). Each vehicle type has its own **longest trip** (pickup to drop-off), set in **Admin → Riders & vehicles**. They all start at 5 km, which was the limit for everything before.

- **Customers see vendors as far away as the longest active mode reaches.** If bicycles go 7 km and nothing goes further, vendors up to 7 km away are listed.
- **A delivery mode can only be chosen when it covers the trip.** One that doesn't shows "only goes up to 1.5 km".
- **Riders only see, are alerted about and can accept deliveries their vehicle covers,** even after an order is offered to every mode.
- **Too far for every mode:** the order is refused with the real limit, for example "The longest delivery we do is 7 km".
- The same limits apply to Request Rider (each leg of a batch) and Cydex Express.
- **How close riders must be:** each vehicle type has a distance to see and accept new orders, and a distance to be alerted to them (Admin → Riders & vehicles, both 5 km to start with; the alert distance is no more than the other). Walking riders can be set closer.

### Preferred delivery mode

The customer picks a **Preferred delivery mode** from the active vehicle types. Walking shows as **EcoChampions**.

- **Bicycle is the default.** A mode can only be picked while a rider using it is free nearby and it covers the trip; the others show "no rider free right now" or how far they go.
- **Riders with that vehicle get the order first.** Only they see it in Available Orders and get the "order nearby" alert.
- **After 10 minutes with no taker** (`app_config.preferred_mode_wait_minutes`, counted from when the vendor accepted, or when an Express delivery or rider request went live), it's offered to every nearby rider, and the customer is told: "No … rider picked this up in time, so we've offered it to our other delivery partners too." The job `widen-preferred-orders` runs every minute. The price doesn't change.
- An admin reassigning a rider isn't limited by the mode.

### Estimated delivery time

Worked out per delivery mode from real deliveries (`delivery_eta`): the average minutes per km over the last 90 days of delivered orders with that vehicle, times the distance, **rounded up to the nearest 5 minutes**. Until a mode has 5 tracked deliveries, the vehicle type's average speed (set by the admin) is used.

- Shown as a range: the ride alone, up to the ride plus the vendor's preparation time. For example "20–35 min".
- Shown on the vendor's page, at checkout for the chosen mode, and on the order page.

### Paying: wallet first

- **The customer's wallet pays first**, and Squad (card or transfer) is only asked for the rest. The step before payment shows the split.
- If the wallet covers everything, the order is paid at once and no card step appears.
- If the customer doesn't finish the card payment, the wallet part **goes back to their wallet after 30 minutes** and the order is cancelled (job `release-unpaid-wallet-orders`, every 5 minutes). Until then the order page shows **Pay ₦…** to finish.
- Refunds return everything paid, wallet and card, to the wallet.

### Promotions and coupons

Two optional limits (migration [`20261025100000_partnerships_and_order_radius.sql`](../supabase/migrations/20261025100000_partnerships_and_order_radius.sql)):

- **Email domains:** a promotion can be only for people whose email ends with given domains, for example `gmail.com` or `ui.edu.ng` (which also covers `student.ui.edu.ng`). Others don't see it in their offers and can't use its code ("That coupon is only for @ui.edu.ng email addresses").
- **Vendor partnerships:** a promotion for customers that only applies to orders from chosen partner vendors, on the delivery fee or Service Charge. It isn't offered for Cydex Express or other vendors.

Partner vendors can also have their own commission on sales and on rider requests instead of the standard rates (`vendor_partners`; `vendor_commission_rate()` and `rider_request_commission_rate()` pick theirs if set). Set under **Admin → Promotions → Vendor partnerships**.

Migration [`20261013400000_promotions.sql`](../supabase/migrations/20261013400000_promotions.sql). Set up in **Admin → Promotions** ([ADMIN.md](ADMIN.md#promotions)).

Limits and audiences were added in migration [`20261014100000_promotion_audience_limits.sql`](../supabase/migrations/20261014100000_promotion_audience_limits.sql).

- **Automatic promotions** apply by themselves; **coupons** need the code entered when paying.
- **Both show under Offers for you** on the home page of everyone who can still use them, coupons with their code and a copy button (migration [`20261015000000_offers_with_codes.sql`](../supabase/migrations/20261015000000_offers_with_codes.sql)). An admin can keep a promotion out of the list with its **Show in "Offers for you"** switch; it still works.
- **At checkout** (orders, Cydex Express and single rider requests):
  - an automatic promotion shows in a green **Offer applied** box with the saving, as well as on its own line in the price;
  - the person's coupon codes are listed, and tapping one applies it;
  - the payment step and the cart show the discount too.
- **One discount per order** on what someone pays: a valid coupon first, otherwise whichever promotion saves the most.
- **Who it's for** decides what it takes money off:

  | For | Takes money off |
  |---|---|
  | **Customers** | The Service Charge, the delivery fee (orders and Cydex Express), or the items of one business |
  | **Vendors** | Request Rider (the delivery fee or its commission), or the commission Cydex takes from their sales |
  | **Riders** | The commission Cydex takes from the delivery fee, so they keep more of it |
  | **Everyone** | The delivery fee, the Service Charge, or commission, for whoever it applies to |

- **Limits (both optional):**
  - **Only the first N people.** Once N different people have used it, nobody new gets it. Those N can keep using it.
  - **N uses for each person.**
  - A **use** is an order that's paid and not cancelled or rejected. An unpaid order holds a use for 30 minutes. Cancelling or refunding gives the use back.
  - People see what's left: "2 uses left" in their offers and at checkout. A coupon that can't be used says why: "This coupon has been fully claimed" or "You've already used this coupon as many times as it allows".
- **Commission promotions** have no coupon code.
  - A vendor's is fixed when the order is placed; they see the lower commission on the order.
  - A rider's is fixed when they accept the delivery, and taken off again if an admin relieves or replaces them.
- **Who pays for it:** Cydex, or (for a business's items only) the business. A business-funded discount comes off the vendor's payout before commission; the vendor sees it as "Your promotion discount". Without a rider promotion, riders get their usual share of the full delivery fee whatever the customer's discount.
- Conditions: a maximum distance, particular delivery modes, and start and end dates.
- **Minimum order** (customer promotions only, optional; `promotions.min_order_amount`, migration [`20261112100000_promotion_min_order.sql`](../supabase/migrations/20261112100000_promotion_min_order.sql)): the items, after product discounts and before the delivery fee and Service Charge, must come to at least this much. Below it, a coupon says how much more to add ("This coupon is for orders of ₦5,000 or more. Add ₦1,200 more to use it.") and an automatic promotion is listed at checkout with the amount still needed. Cydex Express has no items, so it never gets these promotions.
- **Batches** of rider requests aren't discounted; single requests are.

## Opening hours and preparation time

Migration [`20261013000000_vehicles_categories_hours.sql`](../supabase/migrations/20261013000000_vehicles_categories_hours.sql).

- Vendors set their **opening hours** for each day and their **preparation time** when they register, and can change them in **Settings → Hours**. Closing after midnight is supported. Times are Nigerian time.
- **Customers** see Open or Closed, today's hours and the preparation time on vendor cards, and the full week on the vendor's page.
- **Orders are only accepted during opening hours.** Customers can still browse a closed vendor, but checkout is disabled and the database refuses the order.
- A vendor who hasn't set hours yet counts as always open.

## Products and stock

Stock is optional for each product (migration [`20261001000000_product_stock.sql`](../supabase/migrations/20261001000000_product_stock.sql)).

| | **Track stock** ticked | **Track stock** not ticked |
|---|---|---|
| Stock number | Required | None |
| Available to customers | While stock is above 0. At 0 it shows **Out of stock** automatically. | When the vendor's **Available** switch is on |
| Vendor controls | Edit the product to restock | The **Available** switch on the Products page, or on the edit page |

- **Stock goes down when an order is paid for**, not when it's placed, so unpaid orders don't hold stock.
- **Stock goes back up** if a paid order is cancelled by the customer or rejected by the vendor.
- **Product categories** come from the vendor's business category (set by the admin). Restaurants get Main meals, Drinks, Sides & extras and so on; Shops get Groceries & staples, Snacks & biscuits and so on.
- **Customers can't order more than is in stock.** Checkout fails with "Only 3 of Jollof left. Reduce the quantity in your cart."
- **Unavailable products still show to customers**, greyed out and labelled "Out of stock" or "Unavailable", with Add to cart disabled. Available products are listed first.
- **Two customers can both check out the last item** if neither has paid yet. Whoever pays second takes the stock to 0 (it never goes negative), and the vendor can reject that order to refund it.

### Discounts

Vendors can discount a product by a percentage (under 100%) or an amount in naira (less than the price), from **Add product** or **Edit product** (migration [`20261024100000_product_discounts.sql`](../supabase/migrations/20261024100000_product_discounts.sql)).

- **Customers pay the discounted price.** `cart_subtotal` and `place_order` charge `product_sale_price(price, discount)`, rounded to the kobo, so the vendor's items total and commission are worked out on the discounted price.
- **Customers see the old price crossed out** on product cards, the product page and in the cart, with a "20% off" or "₦500 off" label.
- Each order item keeps the price before the discount (`order_items.list_price`) beside what was charged (`unit_price`).
- The discount is the vendor's: Cydex doesn't pay for it. Admin promotions on items from a business are separate and can apply on top.
- The vendor's product form no longer asks for a carbon impact.

## Ratings

Migration [`20261001100000_storefront_and_ratings.sql`](../supabase/migrations/20261001100000_storefront_and_ratings.sql).

- **Vendors:** customers rate a vendor from the vendor's page with **Rate vendor**, or from the Orders page.
  - The button appears when the customer has a **delivered** order from that vendor that they haven't rated. That rule is enforced in the database.
  - It's one rating per order.
  - Vendors see their ratings and reviews in Settings → Ratings, and the average shows on their cards and store page.
- **Riders:** customers rate the rider of a **delivered** order, one rating per order. The rider's average is kept in `rider_profiles.rating`.
  - **Pop-up at login:** once per session, the customer is asked to rate the rider of their **most recent delivered order**. It doesn't show if they've already rated that rider, or if they closed the pop-up for that order before (stored in `rider_rating_prompt_dismissals`). When a newer order is delivered, that order is the one asked about.
  - **On the order page:** delivered orders show **Rate your rider** until the rider has been rated.
  - Riders can read their own ratings. Vendors can't see them.

## Customer home and vendor pages

- **Home** shows three sections for the customer's delivery address (within delivery range, see [How far each mode goes](#how-far-each-mode-goes)): **Vendors nearby** (closest 4), **Popular vendors** (most paid orders in the last 30 days, top 4), and **Other vendors** (everyone else). It also has a **See all vendors** button to the full list.
- **Vendor cards and the vendor's page** show the store banner and square logo, store name, Verified or Unverified, rating, distance, and the store address (as text; coordinates are never sent).
- **Logo and banner:** the logo is required at onboarding; the banner is optional (a plain grey background without one). Products without an image show the vendor's business category icon in light grey on a grey background. Vendors upload both in Settings → Account, into the public `store-images` storage bucket in their own folder. The logo is also their profile photo. Product photos and rider profile photos go there too: every photo is shrunk in the browser (longest side 1200 px for products, 1600 px for banners, 512 px for logos and profile photos, as WebP where possible) and only its URL is saved on the row ([`src/lib/uploads.ts`](../src/lib/uploads.ts)). Photos saved earlier as base64 text are moved into the bucket by the one-off script [`scripts/move-base64-images-to-storage.mjs`](../scripts/move-base64-images-to-storage.mjs).
- **Vendor pages load only that vendor's products**, cached per vendor, and the vendor's rating is fetched once per page and shared by every product card.
- **One vendor per order:** adding an item from a different vendor than the one in the cart opens a dialog with **Keep current cart** or **Start new cart**. Browsing other vendors doesn't empty the cart, and checkout always uses the cart's vendor.

## Request a rider

For orders a vendor's customer placed with them directly (by phone, WhatsApp or in person), the vendor can ask Cydex for a rider: sidebar → **Request Rider**. Migration [`20261001200000_rider_requests.sql`](../supabase/migrations/20261001200000_rider_requests.sql).

1. **The vendor enters the customer's details:** name, phone, **email** (required), delivery location (pin-drop map), optional directions, and what's being delivered. They can search their **saved customers** and pick one, or tick "Save this customer" (table `vendor_customers`). They also choose the preferred delivery mode.
2. **Price:** the same delivery fee as customer orders (distance × the mode's price per km + ₦500, as far as the delivery mode goes), **plus a 10% commission on it**. The rate is `pricing_config.rider_request_commission_rate`. If no rider is free, the request is refused before payment. A vendor promotion or coupon comes off here.
3. **Payment:** the vendor's **wallet** pays first.
   - If it covers the whole amount, the request goes live immediately.
   - Otherwise the rest is paid **by card** (the squad-checkout function charges only that part), and the request goes live when Squad confirms.
4. **Live = `ready_for_pickup`.** Nearby riders are notified, and a rider accepts it like any order. They see "A package from the vendor" with the vendor's description instead of an item list, and the customer's phone and directions.
5. **Delivery code:** the recipient is **emailed** the delivery code as soon as the request is paid, with a short introduction to Cydex and a link to usecydex.app. The **vendor** sees the code too and can pass it on. The rider enters it on arrival to complete the delivery. Pickup works as normal, with the rider's pickup code entered by the vendor.
6. **Money:** on delivery, the rider gets the usual 85% of the delivery fee. Cydex keeps the other 15% plus the commission. Nothing is credited to the vendor.

| Example (₦1,000 delivery fee) | |
|---|---|
| Vendor pays | ₦1,100 |
| Rider gets | ₦850 |
| Cydex keeps | ₦150 + ₦100 = ₦250 |

- **Cancelling:** the vendor can cancel until a rider accepts. Everything they paid goes back to their wallet. A card payment that lands after cancelling is refunded too, without returning the wallet part twice.
- **Where they appear:** requests are an order type (`orders.order_type = 'rider_request'`, no customer account). They show under Request Rider, and in the vendor's order history under the **Rider requests** tab. They're kept out of the vendor's sales stats. Customers never see them.

### Batches

Migration [`20261013300000_rider_batches.sql`](../supabase/migrations/20261013300000_rider_batches.sql). On Request Rider, the vendor chooses **Single** or **Batch**.

- **A batch is several drop-offs collected in one trip** (up to 5, `app_config.batch_max_stops`). Each drop-off has its own customer, location, items and **its own delivery code**, emailed to that recipient.
- **Each drop-off is priced separately:** the first from the store, each next one from the drop-off before it. Each leg has to be within how far the chosen delivery mode goes.
- **Paid together**, wallet first and then card, under one batch number (`BAT-…`).
- **One rider takes the whole batch.** Accepting any drop-off takes them all. There's one pickup code for the batch, and the rider delivers the drop-offs in order.
- The vendor can cancel a batch until a rider accepts it.

## Cydex Express

Migration [`20261013200000_express_and_requests.sql`](../supabase/migrations/20261013200000_express_and_requests.sql). Customer sidebar → **Cydex Express**: send your own item from one place to another.

1. **The customer chooses** the pickup point and the drop-off (saved addresses or the map, as far apart as the delivery mode goes), the recipient's name, phone and **email**, what they're sending, the preferred delivery mode and an optional coupon.
2. **Price:** the delivery fee plus a **15% Service Charge on it**. Wallet first, then card. Refused before payment if no rider is free near the pickup.
3. **Once paid it's live** (`ready_for_pickup`): there's no vendor step. When the rider gets there and taps **I'm at the pickup point** (`at_vendor`), the sender gets an urgent **Your rider is here**. It shows in the customer's Orders as "Cydex Express", with tracking.
4. **Pickup:** the rider shows their pickup code and the **sender enters it** on the order page (`sender_confirm_pickup`).
5. **Delivery:** the recipient is emailed the delivery code; the sender sees it too. The rider enters it at the drop-off.
6. **Cancelling:** until a rider accepts. Everything paid goes back to the wallet.
7. **Money:** the rider gets 85% of the delivery fee; Cydex keeps the rest and the Service Charge.

| Example (₦1,000 delivery fee) | |
|---|---|
| Customer pays | ₦1,150 |
| Rider gets | ₦850 |
| Cydex keeps | ₦150 + ₦150 = ₦300 |

## Manual orders (WhatsApp)

Orders customers place on WhatsApp, delivered by a registered rider from a registered vendor or picked up from a customer, are logged by an admin afterwards (**Admin → Orders → Add order manually**) so they count in Cydex's orders and revenue. Migration [`20261205100000_manual_orders.sql`](../supabase/migrations/20261205100000_manual_orders.sql). Full details: [ADMIN.md → Manual orders](ADMIN.md#manual-orders-whatsapp).

- **Order type `manual`**, saved straight as `delivered` and `paid`, dated when it happened. It never goes through the statuses above: no rider alert, no handover codes, no status notifications, no settlement trigger. There's no customer account; the customer's phone (and name, if given) and the drop-off are kept in `delivery_address`, like a rider request.
- **Money is typed by the admin:** the delivery fee (required), and optionally Cydex's commission from the rider, a service charge, the items value and Cydex's commission from the vendor. A `payment_holds` row (already `released`) records the split, so it counts in the Overview and Earnings like any order.

  | Example: ₦1,500 delivery fee, nothing else | |
  |---|---|
  | Customer paid | ₦1,500 |
  | Rider got | ₦1,500 |
  | Cydex keeps | ₦0 |

- **Wallets are off by default.** Only if the admin ticks the vendor's or rider's wallet is their share added (vendor: a sale; rider: a delivery earning) and are they notified. Only someone credited sees the order: the vendor in their Orders, the rider in their deliveries. Customers never see manual orders.
- **Not counted** towards rewards, rider challenges or referral goals.

## Handover codes

Two 4-digit codes are created when the vendor accepts an order (table `order_handover_codes`).

| Code | Shown to (gives it) | Entered by (receives it) | Moves the order to |
|---|---|---|---|
| **Pickup code** | Rider, on their order screens once they accept the delivery | Vendor, after tapping **Hand to rider** (`rider_assigned`, `picking_up` or `at_vendor`). Handing over also marks the order ready if the vendor hadn't. | `out_for_delivery` |
| **Delivery code** | Customer, on the order detail page once the vendor accepts | Rider, after tapping **Complete delivery** | `delivered` |

- **Only the giver can see each code.** The database only returns the pickup code to the order's rider and the delivery code to the order's customer. The vendor never sees either, and the rider never sees the delivery code.
- **A wrong code changes nothing.** The screen says it's incorrect; after **5 wrong tries** the code is locked and the order needs support.
- Once used, the code card shows that the handover was confirmed.
- The old single `verification_code` (shown to riders, checked against a hardcoded "1234") has been removed.

## Payment confirmation

Squad calls now happen on the server, in Supabase Edge Functions ([`supabase/functions/`](../supabase/functions/)). The Squad secret key is no longer needed in the browser to take payments.

1. **Checkout:** the app calls `squad-checkout` (`initiate`). It starts a Squad checkout for the order's `total_amount` **as stored in the database**, never an amount from the browser.
2. **Return from Squad:** the confirmation page calls `squad-checkout` (`verify`). The function asks Squad for the transaction's real status and amount.
3. **Webhook:** Squad also calls `squad-webhook`, which checks Squad's signature (`x-squad-encrypted-body`, HMAC-SHA512 of the body) and does the same verification. This covers customers who close the tab before returning.
4. Both paths call `confirm_order_payment`, which:
   - marks the order `paid` only if the amount matches the order total exactly;
   - does nothing if the order is already paid, so the return page and the webhook can both run;
   - if the customer **cancelled before the payment landed**, refunds it straight to their wallet.

## Refunds

When a paid order is cancelled by the customer or rejected by the vendor, `refund_order` runs in the same step:
- the full `total_amount` is added to the customer's wallet (`customer_wallet.available_balance`);
- a `refund` row is written to `customer_transactions`;
- the payment hold is marked `refunded` and the order's `payment_status` becomes `refunded`;
- the customer gets a notification and an email.

Refunds used to be done by the vendor's browser; those access rules have been removed.

## Wallets

Wallet balances are only changed by the database; users can read their wallet but not write it (migration [`20260930100000_wallets_server_side.sql`](../supabase/migrations/20260930100000_wallets_server_side.sql)).

- **Wallets are created automatically** when an account is created, and a new virtual account is linked to its wallet automatically.
- **Credits:** order settlement on delivery (vendor, rider), refunds (customer) and reward wallet bonuses (everyone, see [Rewards](#rewards)).
- **Minimum withdrawal:** vendors and riders can't withdraw less than **₦3,000** at a time (migration [`20261014300000_minimum_withdrawal.sql`](../supabase/migrations/20261014300000_minimum_withdrawal.sql)). The amount is `app_config.min_payout_amount`. Customers withdrawing a refund aren't limited.
- **Withdrawals:**
  1. `request_payout(amount, bank account)` checks the balance and the bank account, deducts the amount, and creates a `pending` payout request, with a 1.5% fee taken from the amount sent. The user is told it's waiting for approval, and admins are notified.
  2. **An admin approves it** (Admin → Money → Withdrawals). While withdrawals are set to **manual bank transfer**, the admin sends the money from Cydex's bank account and marks it paid ([ADMIN.md → Withdrawals need an admin](ADMIN.md#withdrawals-need-an-admin)). Set to **Squad**, the `squad-payout` Edge Function sends the Squad transfer and marks it `completed` if Squad confirms straight away, otherwise `processing`. An admin can instead **reject** it with a reason: it becomes `cancelled` and the amount goes back to the wallet.
  3. If Squad rejects the transfer, or a later status check (the admin's **Check status**, or the `payout-status-sweep` job that runs every 10 minutes) says it failed, the request becomes `failed` and the amount goes back to the wallet, once, with a notification. The same checks mark a successful transfer `completed`.
  
  See [ADMIN.md → Withdrawals need an admin](ADMIN.md#withdrawals-need-an-admin).
- Users can view their payout requests but can't create or change them directly.

## Rewards

Admins set rewards under **Admin → Rewards** ([ADMIN.md → Rewards](ADMIN.md#rewards)); migration [`20261024200000_rewards.sql`](../supabase/migrations/20261024200000_rewards.sql).

| Counts | For | How it's measured |
|---|---|---|
| Orders completed | Customers, vendors | Delivered orders (customers: orders and Cydex Express; vendors: their customer orders) |
| Amount spent | Customers | `total_amount` of delivered orders: what they paid by card or wallet, after any discount |
| Amount sold | Vendors | The items total (`subtotal`) of delivered orders |
| Deliveries completed | Riders | Delivered orders (not manual logs of WhatsApp orders) |
| Distance covered | Riders | `distance_km` of delivered orders (not manual logs) |
| Time online | Riders | Time with the status **available**, from `rider_online_sessions` (recorded from when this went live) |
| New fastest delivery | Riders | Pickup to drop-off time, on trips of at least the set distance |

- **Progress counts from the reward's start**, and only within its dates. Daily and weekly challenges (riders only) count from the start of the day, or of the week (Monday), Nigerian time.
- **When it's earned:** checked when an order is delivered (for its customer, vendor and rider), when a rider goes offline, and every 10 minutes for riders online (`evaluate-online-rewards`). Each achievement is earned once per person; each challenge once per day or week. **New fastest delivery** is earned every time a rider beats their own best time; their first trip after the reward starts sets the time to beat.
- **Wallet bonuses** go to the wallet's available balance with a transaction in the user's history: customers' as **Reward** (used first when they pay), vendors' as **Reward** and riders' as **Bonus** (both withdrawable, and counted in total earned).
- **Discount offers** become a personal promotion (`promotions.user_id`) only that person can use, listed under **Offers for you** and applied automatically, for the number of orders and days the admin set.
- The user is notified ("Reward unlocked: …"); tapping it opens their rewards.
- **Where people see them:** customers and vendors under **Rewards** in the menu, riders under **Profile → Achievements**, each with the reward, a progress bar and when it ends or resets. Riders also see running daily and weekly challenges at the top of **Current Deliveries**; the section is hidden when there are none.

### Referrals

Every customer, vendor and rider has a referral code (`profiles.referral_code`, like `CX7KQ2MP`) on the **Referrals** tab of their Profile (vendors: Settings), with buttons to copy the code or a sign-up link (`/auth?ref=CODE&role=…`, which opens Sign up with the code filled in; the person still picks Customer, Vendor or Rider themselves). Migration [`20261025000000_referrals.sql`](../supabase/migrations/20261025000000_referrals.sql).

| Kind of account | Referrer gets | Once the new account has |
|---|---|---|
| Customers | ₦500 | 2 delivered orders (orders or Cydex Express) |
| Riders | ₦1,000 | made 2 deliveries (manual logs of WhatsApp orders don't count) |
| Vendors | ₦1,000 | made 5 sales, or had 3 rider requests delivered |

- Admins can change each reward and goal, or pause a programme, under **Admin → Rewards → Referrals**. Changes apply to referrals not yet rewarded.
- **A code only works for the same kind of account.** The sign-up form checks the code first (`check_referral_code`) and says why one can't be used ("That code is for vendors"). Someone who didn't enter a code at sign-up can add one on their Referrals tab until their first order, delivery or sale. Each person can be referred once, and not with their own code.
- **The reward is paid when an order is delivered** and the referred person reaches the goal: into the referrer's wallet (available balance), with a transaction in their history: **Reward** for customers and vendors, **Bonus** for riders, described "Referral reward: Ada joined with your code". The referrer is notified; tapping it opens their wallet (riders: Earnings).
- Users don't see a list of the people they referred: they see each reward in their wallet or earnings history.
- Admins see every referral and its progress under **Admin → Rewards → Referrals**, and the rewards paid under **Money → Rewards**.

### Delivery goal

Riders set how many deliveries they aim for each day under **Profile → Personal → Daily delivery goal** (1 to 100, 10 to start with; `rider_profiles.daily_delivery_goal`). The **Deliveries** card on the Earnings page shows today's progress towards it.

## When vendors and riders are paid

Nothing is credited until the order is `delivered`. (Manual logs of WhatsApp orders are the exception: they're credited only if the admin ticks the vendor's or rider's wallet when logging them; see [Manual orders](#manual-orders-whatsapp).) On delivery the existing settlement (`process_order_settlement`) releases the payment hold: the vendor gets the items total minus the 10% commission, and the rider gets 85% of the delivery fee. See [PRICING_MODEL_IMPLEMENTATION_PLAN.md](PRICING_MODEL_IMPLEMENTATION_PLAN.md#how-the-money-is-split).

What each person sees on an order:

| | Sees | Doesn't see |
|---|---|---|
| **Customer** | Items, Service Charge, delivery fee, total | – |
| **Vendor** | Items with prices, items total, Cydex commission, amount credited (or to be credited) | The Service Charge, the delivery fee or the customer's total |
| **Rider** | Items and quantities (to check before leaving the vendor), delivery fee, Cydex commission, amount credited (or to be credited) | Item prices or the order total |

## Notifications

Created by the database (`notify_order_events` trigger, `welcome_new_user` trigger, `refund_order`) in the `notifications` table, and shown on each role's **Notifications** page with a live unread badge (capped at "9+"): in the sidebar, the mobile menu, and as a bell in the mobile top bar. New notifications also pop up as a toast while the app is open. **Mark all as read** clears the badge.

| Event | Customer | Vendor | Rider |
|---|---|---|---|
| Account created | Welcome + **email** | Welcome + **email** | Welcome + **email** |
| Payment confirmed | Payment confirmed + **email** | New order | |
| `accepted` | Order accepted (the vendor is preparing it, we're finding a rider) | | **Order nearby**: "being prepared" (riders within their vehicle type's alert distance of the pickup, whose vehicle covers the trip; offline riders too, at most once every 10 minutes, see [Statuses](#statuses)) |
| Vendor marks it ready | *(nothing)* | | **Order is ready** to the rider who accepted; with no rider yet, Order nearby again |
| `ready_for_pickup` (Express, rider requests) | Finding you a rider (Express) | Finding you a rider (rider requests) | Order nearby |
| `ready_for_pickup` (collection orders) | Order ready to collect | | |
| `rider_assigned` | Rider assigned | Rider assigned (customer orders; asks them to mark it ready if they haven't) / Rider on the way (rider requests) | |
| `picking_up` | Rider heading to vendor | | |
| `at_vendor` | Rider at the vendor; Express: **Your rider is here** (urgent) | **Rider is here** (urgent: longer chime, stays on screen) | |
| `out_for_delivery` | Order on its way | Order picked up | |
| `arrived` | **Your rider is around** (urgent: longer chime, stays on screen) | Rider is around (rider requests only) | |
| Preferred mode not taken in 10 minutes | Finding another rider | Same (rider requests) | Order nearby, to every nearby rider |
| Rider set offline for being idle | | | Shown in the app's location bar, with **Go online** |
| `delivered` | Order delivered | Delivered, with the amount credited | Delivery complete, with the amount credited |
| `cancelled` | Order cancelled | Order cancelled (only if it had been paid) | |
| Cancelled by an admin | Order cancelled by Cydex, with the reason | Same | Delivery cancelled, with the reason |
| `rejected` | Order rejected, with the vendor's reason | | |
| Refund | Refund issued + **email** | | |
| Broadcast from an admin | Announcement, and/or an **email** | Same | Same |
| WhatsApp order logged and credited to them | | Order added to your wallet, with the amount | Earning added to your wallet, with the amount |
| A credited WhatsApp order removed | | Order removed, with the amount taken back and the reason | Same |
| Hire-purchase repayment taken, overdue, or plan changed | | | Hire purchase notice; tapping it opens **Repayments** (see [ADMIN.md → Hire-purchase](ADMIN.md#hire-purchase)) |

"Welcome" is sent when the account is created, which is also the user's first login.

### Emails

Emails are queued in `email_outbox` by the database and sent by the `send-emails` Edge Function, through [Brevo](https://www.brevo.com). Until that's set up (see below), emails stay queued and nothing is lost; notifications in the app work regardless.

Every email uses one Cydex template (logo header, heading, a highlighted box for codes and amounts, a button, and a footer with usecydex.app). Emails sent: welcome, payment confirmed, refund, **announcements** (admin broadcasts), **delivery code** (to the recipient of a rider request or Cydex Express delivery), and the verification emails in [VERIFICATION.md](VERIFICATION.md#emails).

**Website contact form and newsletter** (migration [`20261026000000_contact_and_newsletter.sql`](../supabase/migrations/20261026000000_contact_and_newsletter.sql)):
- The Contact page's form calls `submit_contact_message` (no account needed). The message is saved in `contact_messages` and emailed to the Cydex inbox (`contact_inbox()`: hello@usecydex.app, or `app_config.contact_inbox` if set) with **Reply-To** set to the sender, so the team can answer straight from their inbox. Limited to 3 messages an hour from one email and 60 an hour in total. Admins are notified, and handle messages under **Admin → Messages** (unresolved, in progress or resolved, with an internal note; `admin_contact_messages`, `admin_set_contact_message_status`).
- The footer's newsletter form calls `subscribe_newsletter`, which saves the email in `newsletter_subscribers` (one row per email). Nothing is sent yet; admins see the list (and can download it) under **Admin → Messages → Newsletter**.

## Setup still needed

Deploying the migrations and functions, setting the Squad secrets and webhook, and setting up emails are listed in [APP_TODO.md → General](APP_TODO.md#general).

## Admin tools

Admin → Orders → open an order. Migration [`20261007200000_admin_order_tools.sql`](../supabase/migrations/20261007200000_admin_order_tools.sql). For cancelling and refunding, unlocking codes and everything else on the admin order page, see [ADMIN.md → Order details](ADMIN.md#order-details).

- **Relieve rider:** for orders that are `rider_assigned`, `picking_up` or `at_vendor`, before the rider collects them.
  - A customer order goes back to `accepted` (Express and rider requests to `ready_for_pickup`) and shows **first** in nearby riders' Available Orders (`orders.dispatch_priority`). Nearby riders are alerted again; the customer isn't told the vendor accepted a second time.
  - The relieved rider is told the admin's reason.
- **Reassign rider** (or **Assign a rider**): for paid delivery orders that are `accepted`, `ready_for_pickup`, `rider_assigned`, `picking_up` or `at_vendor`.
  - The admin picks from verified riders, listed online first and then nearest to the pickup. Riders already on a delivery can't be picked.
  - The order is the new rider's straight away. The old rider (if any), the new rider and the customer are notified.
- **Both:** need a reason, and **replace the pickup code**, so a previous rider's code stops working.
- **Removed:** the screen's old buttons that set statuses directly ("Confirm", "Processing", "Mark delivered", "Cancel"). They skipped handover codes, refunds and settlement, and used status names the database no longer accepts.

## Known gaps

- **Riders could read item prices** by querying the database directly; the app just doesn't show them. Hiding them fully needs a separate view for riders.
- **One rider per order at a time**, and one active delivery per rider (a batch counts as one). There's no reassignment if a rider drops an order; an admin has to step in.
- **Idle riders:** a rider showing as available who hasn't taken an order for 30 minutes (set in Admin → Riders & vehicles) is set offline until they open the app again or tap **Go online**.
- **A locked code** (5 wrong tries) has no self-service reset; an admin unlocks it from the order page.
