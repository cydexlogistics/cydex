# Admin

What admins can see and do, and how it works underneath. Admins log in at `/admin/login` (or the normal login) and land on the Overview.

Most of this lives in migration [`20261008000000_admin_tools.sql`](../supabase/migrations/20261008000000_admin_tools.sql). Every admin function checks the caller is an admin (`require_admin()`), and every admin action is written to the activity log.

Before an action runs, the admin is asked **"Are you sure…?"**. Actions that affect someone else (cancelling, rejecting, suspending, hiding) also need a reason.

## Pages

| Page | What it's for |
|---|---|
| **Overview** | A To do list, money for a chosen period, a chart, live numbers and stuck orders. See below. |
| **Metrics** | Two tabs, for a chosen period compared with the one before. **Overview**: orders (paid, pending, delivered), orders by type, sign-ups and verifications, and vehicles used. **Behaviour**: app opens, peak hours, active vs onboarded users, retention, order fulfilment and speed. See below. |
| **Orders** | Every customer order, rider request, Cydex Express and **manual log** (a WhatsApp order an admin added). Search by order number, customer, vendor, rider or recipient, and filter by status and type. Open an order for its full details and the support actions. **Add order manually** logs a WhatsApp order: see [Manual orders](#manual-orders-whatsapp). |
| **Money** | Six tabs: Earnings (the per-order breakdown), Withdrawals (approve or reject), Wallets, Held funds, Customer payments and Rewards (every reward given out). |
| **Users** | Everyone, with their role, status and verification. Open a person's full details, edit a name or phone, suspend or reinstate customers, register a vendor or rider, and invite or remove admins. |
| **Verifications** | Review vendors and riders, and manage business categories. See [VERIFICATION.md](VERIFICATION.md). |
| **Reviews** | Vendor and rider reviews. Hide fake or abusive ones. |
| **Pricing** | The delivery charge, Service Charge and commissions, with the change history. |
| **Riders & vehicles** | The vehicle types riders can register, each with its own price per km, and how long an idle rider stays online. |
| **Promotions** | Two tabs. **General:** discounts and coupon codes for customers, vendors and riders, with limits, optionally only for some email domains. **Vendor partnerships:** partner vendors with their own commission rates, and promotions for customers ordering from them. |
| **Rewards** | Two tabs. **Rewards:** achievements for customers, vendors and riders, and daily or weekly challenges for riders, each with a wallet bonus or a personal offer. **Referrals:** the referral reward and goal for each kind of account, and every referral. See below. |
| **Hire-purchase** | Plans for riders (a bike, a phone) repaid from their wallet: set one up with a breakdown to check before saving, follow repayments, record payments made outside the app. See below. |
| **Broadcasts** | Announcements to customers, vendors or riders, as a notification, an email or both. |
| **Support** | Live chats with customers, vendors and riders: pick up a waiting chat, reply, transfer it to another admin or end it, and read past chats. See below. |
| **Messages** | Messages from the website's contact form: reply by email, mark each one unresolved, in progress or resolved, and keep an internal note. A **Newsletter** tab lists sign-ups, with a CSV download. Admins are notified of each new message, and unresolved ones show in the Overview's To do list. |
| **Notifications** | The admin's own notifications (withdrawals to approve, verifications to review), with a bell on mobile. |
| **Emails** | Emails the app sends. Retry failed ones. |
| **Activity log** | Who did what, newest first. |
| **Security** | Placeholder with sample data, kept for planning. Not connected yet. |

Lists show 10 rows per page, here and across the app (`PAGE_SIZE` in [`src/lib/pagination.ts`](../src/lib/pagination.ts)).

## Overview

- **To do:** shows lines like "You have 3 verifications to review" or "You have 2 withdrawal requests waiting for approval", plus stuck orders, orders waiting for a rider, riders behind on hire-purchase repayments and failed emails. Each line links to the right page.
- **Period filter:** Today, Last 7 or 14 days, This month, Last month, Last 3 or 6 months, All time or Custom dates. It starts on **This month**, as do the date filters on Money → Earnings, Money → Rewards and Metrics. It drives the money figures, the order and activity boxes and the chart.
- **Total orders:** paid orders in the period (the same orders as Total transactions), with how many were delivered underneath. It opens **Orders**. It sits before Active customers, vendors and riders.
- **Total transactions:** everything paid through Cydex in the period (customer orders, vendors' rider requests, Cydex Express and manual logs of WhatsApp orders, each manual log on the date the order happened), including payments refunded later. The refunded amount is shown underneath, and under the revenue a line says how many were rider requests and manual logs.
- **Total revenue (Cydex):** Cydex's cut of orders **delivered** in the period, split by where it came from:
  - **From customers:** the Service Charge.
  - **From vendors:** the commission on items, plus the commission on rider requests.
  - **From riders:** the part of the delivery fee riders don't get (15% today).
  - **From withdrawal fees:** the 1.5% fee on withdrawals that were actually paid out (failed or rejected ones are refunded in full). It covers Squad's per-transfer charge (₦8–₦40), so the real profit is a little lower. Riders and vendors see the fee and what they'll receive before they confirm a withdrawal.
- **Chart:** transactions and revenue, or paid-order counts. It shows one bar per day for periods up to about 3 months, and one per month beyond that.
- **Right now** (not tied to the period): orders today, active deliveries, orders waiting for a rider (paid delivery orders no rider has taken, counted from the moment the vendor accepts; it opens **Orders** filtered to **Waiting for a rider**), riders online, verifications to review, withdrawals to approve, money held for active orders and failed emails.
- **Orders needing attention:** paid orders stuck longer than usual (`admin_orders_needing_attention()`, migrations [`20261205400000_attention_under_20_minutes.sql`](../supabase/migrations/20261205400000_attention_under_20_minutes.sql) and [`20261205500000_new_order_flow.sql`](../supabase/migrations/20261205500000_new_order_flow.sql)). The clock starts when the order reached its current step, and the order leaves the list once it moves on. An order can show for more than one reason (for example no rider yet and not marked ready).

  | Status | Flagged after |
  |---|---|
  | Paid, vendor hasn't accepted | 15 min |
  | No rider yet (from when the vendor accepted, or the Express delivery or rider request went live) | 15 min |
  | Not marked ready by the vendor (from when they accepted, whether or not a rider has it) | 15 min |
  | Rider assigned, hasn't set off | 15 min |
  | Rider heading to vendor, hasn't got there | 15 min |
  | Rider waiting at the vendor | 15 min |
  | Out for delivery | 30 min |
  | Rider is around, not delivered | 15 min |
  | Any open order with a locked handover code | right away |

## Metrics

**Admin → Metrics** (`/admin/metrics`) has two tabs, both using the same period filter.

### Overview tab

Opens first (`/admin/metrics?tab=overview`). Worked out by `admin_platform_metrics()`, migration [`20261211200000_platform_metrics.sql`](../supabase/migrations/20261211200000_platform_metrics.sql); page [`PlatformMetrics.tsx`](../src/components/admin/metrics/PlatformMetrics.tsx). Badges compare with the previous period, as on the Behaviour tab.

| Section | What it shows |
|---|---|
| **Orders** | Orders placed in the period (a manual log on the date the order happened): placed, **paid** (including ones refunded later), **pending payment** (started, not paid), **delivered**, cancelled (or rejected by the vendor) and refunded. For pending, cancelled and refunded, a fall shows green. |
| **Orders by type** | The orders placed, split into **Direct orders** (customers in the app), **Manual logs** (WhatsApp), **Cydex Express** and **Rider requests**, each with how many were paid and delivered and its share of all orders |
| **Users onboarded** | Customers, vendors and riders who signed up in the period, and how many of them are verified now: vendors and riders through Verifications (with how many are waiting for review), customers once they confirm their email |
| **Vehicles used** | Orders delivered in the period by the rider's vehicle at the time (walking, bicycle, e-bike, motorcycle, car), with each one's share and how many riders used it |

### Behaviour tab

`/admin/metrics?tab=behaviour`. Migration [`20261113000000_app_sessions_and_metrics.sql`](../supabase/migrations/20261113000000_app_sessions_and_metrics.sql). Every figure is worked out by `admin_metrics()`; the date windows (Nigerian time) and the period each is compared with come from [`src/lib/metricsPeriod.ts`](../src/lib/metricsPeriod.ts).

- **App opens** are recorded in `app_sessions`. Each signed-in customer, rider or vendor calls `track_app_open()` when the app starts, comes back to the foreground, and every few minutes while open ([`AppOpenTracker.tsx`](../src/components/AppOpenTracker.tsx)); a gap of 30 minutes or more starts a new open. Admins aren't tracked, and there's no data from before this went live (the page says when tracking started).
- **Period filter:** the same choices as the Overview. Each card has a badge comparing it with the previous period of the same length (none for All time). Which way is "good" for each badge is set in [`metricConfig.ts`](../src/components/admin/metrics/metricConfig.ts).

| Section | What it shows |
|---|---|
| **App opens** | Opens by customers, riders and vendors, and total customers |
| **Peak open times** | Opens by hour of the day for each role; the badge compares the busiest hour with the same hour last period |
| **Active vs onboarded** | Active in the period out of those onboarded by its end. Vendors: accepted at least 1 order (onboarded: verified or approved to trade). Riders: accepted or delivered at least 1 order (onboarded: verified). Customers: at least 1 paid order (onboarded: registered). |
| **Retention** | **Dormant:** onboarded over 14 days ago with no app open in the last 14 days of the period. **Churn:** active last period but not this one, out of those active last period. |
| **Order fulfilment** | Delivered out of: orders paid (customer side), customer orders accepted (vendor side), orders a rider accepted (rider side), with a table per vendor and per rider |
| **Speed** | Average delivery time (rider accepted → delivered) and preparation time (vendor accepted → ready) |

## Money

### Earnings: the breakdown table

One row per delivered order (`admin_earnings()`, built on the `order_money_split` view), with the period's totals at the top and bottom, and a CSV download.

| Column | Customer order | Rider request | Manual log (WhatsApp) |
|---|---|---|---|
| Paid | Items + delivery fee + Service Charge, paid by the customer | Delivery fee + commission, paid by the vendor | Items + delivery fee + service charge, as the admin entered them |
| Vendor got | Items − vendor commission | – | Items − Cydex's commission from the vendor |
| Rider got | Rider share of the delivery fee | Same | Delivery fee − Cydex's commission from the rider |
| Cydex from customer | Service Charge | – | Service charge |
| Cydex from vendor | Vendor commission | Rider-request commission | Commission from the vendor |
| Cydex from rider | Delivery fee − rider's share | Same | Commission from the rider |
| Cydex total | The three above | The three above | The three above |

Paid always equals Vendor got + Rider got + Cydex total. Refunded orders aren't listed, because nothing was kept. Filter by **Manual logs** to see only WhatsApp orders; for those, "Vendor got" and "Rider got" are what they were due, whether it was paid in the app or outside it (see [Manual orders](#manual-orders-whatsapp)).

### Withdrawals need an admin

Vendors and riders can't request less than **₦3,000** at a time (`app_config.min_payout_amount`).

1. A vendor, rider or customer asks to withdraw. `request_payout` takes the money out of their wallet and records a **pending** request. They're told it's waiting for approval, and all admins get a notification.
2. An admin opens **Money → Withdrawals**. The **Send withdrawals by** switch at the top decides how they're paid (`app_config.payout_method`, migration [`20261030100000_manual_payouts.sql`](../supabase/migrations/20261030100000_manual_payouts.sql)):
   - **Manual bank transfer** (the default until Squad enables transfers for Cydex's account): **Pay manually** shows the amount to send and their bank details, with copy buttons. Send it from Cydex's bank account, tick "I've sent it", optionally add the bank's transfer reference and a note, and **Mark as paid** (`admin_mark_payout_paid`). It becomes **Paid** right away, they're told it's been sent, and it shows "Paid by manual bank transfer" with the reference. Squad transfers are refused while this is on.
   - **Squad** — **Approve:** `squad-payout` (`action: 'approve'`) sends the Squad transfer. Two admins can't send the same one twice. If Squad rejects the transfer, the money goes back to the wallet.
   - **Reject** (with a reason): `admin_reject_payout`. The request becomes `cancelled`, the money goes back, and they're told why.
   - **Check status:** asks Squad about a transfer that's still processing. You rarely need it, because of the automatic check below.
3. **Finishing is automatic.** If Squad confirms the transfer straight away, it's marked **Paid** on approval. Otherwise a scheduled job (`payout-status-sweep`, every 10 minutes) checks every withdrawal still "sent" with Squad. Each one becomes **Paid**, or **Failed** with the money returned, and the rider or vendor is notified. Only paid withdrawals count towards withdrawal-fee revenue.

### Pricing

Each save adds a new `pricing_config` row (`admin_update_pricing`), with who changed it and an optional note. New orders use the newest row; orders already placed keep the prices they were charged. The page shows a worked example with the new prices.

| Setting | Allowed |
|---|---|
| Delivery charge (added to every delivery; ₦500) | ₦0 – ₦100,000 |
| Service Charge, vendor commission, rider-request commission | 0 – 50% |
| Rider share of the delivery fee | 50 – 100% |

**Delivery fee = distance × the vehicle type's price per km + the delivery charge.** The price per km is set for each vehicle type on **Riders & vehicles**; there's no minimum fare.

### Riders & vehicles

Migration [`20261013000000_vehicles_categories_hours.sql`](../supabase/migrations/20261013000000_vehicles_categories_hours.sql).

- **Vehicle types:** Walking (customers see "EcoChampions"), Bicycle, Petrol bike and Electric bike to start with. Add more or edit them. For each one:
  - **Price per km**, used for the delivery fee.
  - **Longest trip**, pickup to drop-off, in km (5 to start with). Riders with this vehicle only see deliveries up to this distance, customers can only pick it for trips this short, and customers see vendors as far away as the longest trip of any active type. See [ORDER_FLOW.md → How far each mode goes](ORDER_FLOW.md#how-far-each-mode-goes).
  - **Average speed**, used for delivery time estimates until the type has 5 real deliveries.
  - **Sees new orders within** and **Alerted to new orders within** (km of the pickup, 5 to start with; the alert distance can't be more than the first). Riders with this vehicle only see orders waiting for a rider (from when the vendor accepts) within the first distance, and get the "Order nearby" alert within the second. Keep both small for walking riders (migration [`20261025100000_partnerships_and_order_radius.sql`](../supabase/migrations/20261025100000_partnerships_and_order_radius.sql)).
  - **What riders must give:** nothing (walking); colour and a photo of the vehicle; or also the registration number and registration document.
  - **Name customers see**, if different.
  - **Active:** riders can register with it and customers can pick it as their preferred delivery mode.
- **Idle riders:** the number of minutes a rider can show as available without taking an order before they're set offline (30 to start with; 0 switches it off). They come back online when they open the app again.

### Promotions

Migration [`20261013400000_promotions.sql`](../supabase/migrations/20261013400000_promotions.sql). **Admin → Promotions → New promotion.**

Audiences and limits: migration [`20261014100000_promotion_audience_limits.sql`](../supabase/migrations/20261014100000_promotion_audience_limits.sql).

| Field | Choices |
|---|---|
| **Who it's for** | Customers, vendors, riders or everyone. This decides what it can take money off. |
| **What it takes money off** | **Customers:** the Service Charge, the delivery fee, or the items of one business. **Vendors:** the Request Rider delivery fee, the Request Rider commission, or the commission on their sales. **Riders:** the commission on their deliveries. |
| **Discount** | A percentage, or a flat amount in naira |
| **Who pays for it** | Cydex, or the business (items only) |
| **Limits** | **Only the first … people**, and **Uses for each person**. Leave either empty for no limit. |
| **Minimum order** (customer promotions, both tabs, optional) | The items must come to at least this much (after product discounts, before the delivery fee and Service Charge). Leave empty for any order. Cydex Express has no items, so it never gets these promotions. Migration [`20261112100000_promotion_min_order.sql`](../supabase/migrations/20261112100000_promotion_min_order.sql). |
| **Coupon code** | Leave empty for a promotion that applies by itself; enter a code to make people type it. Commission promotions can't have a code. |
| **Conditions** | Maximum distance in km; one or more delivery modes (rider groups) |
| **Dates** | Start and end |
| **Only for emails at** (General tab, optional) | Email domains, for example `gmail.com, ui.edu.ng`. Only people whose email ends with one of them get it; `ui.edu.ng` also covers `student.ui.edu.ng`. |
| **Show in "Offers for you"** | On to start with. Off: it isn't listed on home pages or among the codes at checkout. A hidden coupon still works for anyone given the code; a hidden automatic promotion still applies by itself. |

- An order gets one discount on what's paid: a valid coupon first, otherwise the promotion that saves the most. A commission promotion for the vendor or rider can apply on top.
- **Limits count paid orders that aren't cancelled.** Cancelling or refunding an order gives the use back.
- **Below the minimum order**, a coupon says "This coupon is for orders of ₦5,000 or more. Add ₦1,200 more to use it." An automatic one is listed at checkout with how much more to add. **Offers for you** shows "orders of ₦5,000 or more", and the admin list shows the minimum.
- The list shows each promotion's state (scheduled, running, fully claimed, ended, off), who it's for, and how many times and by how many people it's been used.
- People see every promotion they can still use under **Offers for you** on their home page, with the uses and places left. Coupons are listed with their code, and offered at checkout, one tap to apply. For a code meant only for particular people, switch **Show in "Offers for you"** off (migration [`20261015100000_promotion_show_in_offers.sql`](../supabase/migrations/20261015100000_promotion_show_in_offers.sql)); the list marks it **Not in offers**.
- **Earnings** has a **Promo cost** column and the Overview shows what promotions cost Cydex in the period, commission promotions included. The row still adds up: customer paid = vendor + rider + Cydex.
- Batches of rider requests aren't discounted.

#### Vendor partnerships

**Admin → Promotions → Vendor partnerships.** Migration [`20261025100000_partnerships_and_order_radius.sql`](../supabase/migrations/20261025100000_partnerships_and_order_radius.sql).

- **Partner vendors:** add a vendor, then optionally give them their own **commission on sales** and **rider request commission** (0–50%). Leave either empty for the standard rate from Pricing. Switching a partner off, or removing them, puts them back on the standard rates. New rates apply to orders settled from then on.
- **Partnership promotions:** like a general promotion, but always for customers, on the delivery fee or Service Charge, and only on orders from the vendors you add. Customers see them under Offers for you with the vendors' names.

### Rewards

Migration [`20261024200000_rewards.sql`](../supabase/migrations/20261024200000_rewards.sql). **Admin → Rewards → New reward.** How rewards are earned and paid: [ORDER_FLOW.md → Rewards](ORDER_FLOW.md#rewards).

| Field | Choices |
|---|---|
| **Title** and **write-up** | What people see. Without a write-up they see the goal ("Complete 10 orders"). |
| **Who it's for** | Customers, vendors or riders. This decides what it can count. |
| **Type** | **Achievement** (earned once), or for riders a **Daily challenge** or **Weekly challenge** (progress starts again each day, or each Monday, Nigerian time; earned once per day or week). |
| **What it counts** | **Customers:** orders completed, amount spent. **Vendors:** orders completed, amount sold. **Riders:** deliveries completed, distance covered, time online (in hours), new fastest delivery. |
| **Reward** | A **wallet bonus** in naira, or a **discount offer**: what it takes money off (as for promotions, without items), the discount, how many orders it covers and how many days they have to use it. |
| **Icon** and **colour** | Shown next to the reward on the user's side. |
| **Dates** | Start (required) and end (optional). Progress counts from the start, so a start in the past counts earlier activity. |
| **Active** | Off hides it and stops it being earned. |

- The list shows each reward's state (scheduled, running, ended, off), who it's for, and how many times and by how many people it's been earned, with the total paid in wallet bonuses.
- **Money → Rewards** lists every reward given in a period, newest first: who got it, what for, and the wallet bonus (or "Offer"). Totals at the top: rewards given, paid into wallets, offers given.
- Editing a reward doesn't take back rewards already given.
- Offers given as rewards are personal (only the winner can use them) and aren't listed under Promotions.

#### Referrals

**Admin → Rewards → Referrals.** Migration [`20261025000000_referrals.sql`](../supabase/migrations/20261025000000_referrals.sql). How referrals work: [ORDER_FLOW.md → Referrals](ORDER_FLOW.md#referrals).

- One card each for customers, vendors and riders: the reward, the goal (vendors: sales, or rider requests), and **On** or **Paused**. While paused, codes can't be used and nothing is paid.
- Below, every referral with who referred whom, the code, progress and the reward paid, filtered by kind and status, with totals.
- Referral rewards are also listed under **Money → Rewards** ("Referral: Ada joined").

### Broadcasts

Migrations [`20261014200000_broadcasts.sql`](../supabase/migrations/20261014200000_broadcasts.sql) and [`20261111000000_repeating_broadcasts.sql`](../supabase/migrations/20261111000000_repeating_broadcasts.sql). **Admin → Broadcasts → New broadcast.**

| Field | Choices |
|---|---|
| **Title** and **Message** | Up to 80 and 2,000 characters. A phone notification shows about the first 180 characters of the message. |
| **Send as** | A notification in the app (which also goes out as a push to people who have push on), an email, or both |
| **Send to** | Customers, vendors, riders, or any mix |
| **Where** | Everyone in those groups, or only people near a place: pick the point on the map or search for an address, then set the radius in km |
| **When** | Now, once at a set time, or **repeat on a schedule** |

- **"Near a place"** means the person has a saved address inside the circle (a customer's delivery addresses, a vendor's store, a rider's home), or, for riders, their last known location is inside it.
- **The form shows how many people it reaches** before you send.
- **Repeating broadcasts** have one or more schedules. Each is a date range and the times of day (Nigerian time) to send it on every day of that range, e.g. the 21st–25th at 9:00 AM and 6:00 PM, plus a second schedule for the 28th–31st at 12:00 PM. Up to 20 schedules, 24 times a day, ending within a year. The form shows how many sends are left and when the next one is. Who it reaches is worked out again at each send.
- **Scheduled broadcasts** are sent by a job that runs every minute (`send-due-broadcasts`). If the job misses a time, that send is skipped rather than sent late.
- **Editing:** a broadcast that is **Scheduled** or **Repeating** (some sends done, more to come) can be edited (**Edit**) or stopped (**Cancel** / **Stop**) until its last send. Edits apply to the sends still to come. A sent broadcast can't be taken back. Edits are in the activity log.
- **Emails** use the Cydex email template (the "announcement" layout) and go only to people who haven't turned email notifications off. Suspended accounts are skipped.
- The list shows when each went out and to how many people; for repeating ones, how many times it has gone out, the last send and the next.

### Support

Migration [`20261101100000_support_chat.sql`](../supabase/migrations/20261101100000_support_chat.sql). Customers, vendors and riders chat with the team from **Support** in their menu; admins answer from **Admin → Support**.

**For customers, vendors and riders**
- One chat at a time. Their first message starts it; until an admin picks it up it shows **Waiting for the team**, and they can keep adding details.
- They see the admin's **first name** only ("Chatting with Tobi").
- Only the admin can end a chat. Ended chats stay in **Your chats** to read back, with **Chat ended** at the bottom, and a message after that starts a new chat.

**For admins**
- The list shows each chat's person, whether they're a **customer, vendor or rider**, and its status: **Waiting**, the **full name** of the admin handling it, or **Ended**. Filter by Open, Waiting, Mine, Ended or All, by account type, or search by name, email or phone. The counts on the filters always show, even on an empty list, and **Waiting** is highlighted when anyone is waiting. **All their chats** on an open chat shows that person's history.
- **Pick up chat** takes a waiting chat. From then on only that admin can reply, **Transfer** it to another admin (who carries on from there) or **End chat**. Other admins can read it but not reply.
- If an admin is removed, their open chats go back to **Waiting**.
- Picking up, transferring and ending are in the activity log.

**Alerts:** each message pushes and chimes for whoever it's for (see [NOTIFICATIONS.md → Support chat](NOTIFICATIONS.md#support-chat)). Messages never appear on the Notifications page. The number on **Support** in the menu counts unread replies for customers, vendors and riders, and for admins the waiting chats plus their own chats with unread messages.

### Hire-purchase

Migration [`20261205000000_hire_purchase.sql`](../supabase/migrations/20261205000000_hire_purchase.sql). **Admin → Hire-purchase → New plan.**

| Field | |
|---|---|
| **Rider** | Any registered rider (search by name, email or phone) |
| **Purpose** | What it's for, e.g. "Electric bike". The rider sees it. |
| **Amount** | The principal, up to ₦100,000,000 |
| **Interest** | **Flat on the total:** the rate is charged once on the amount, and the total is split into equal instalments (₦500,000 at 20% = ₦600,000, so 10 monthly instalments of ₦60,000). **Reducing balance:** the rate is charged every period (month, week or day) on the principal still owed, so instalments are equal but hold more interest early on. 0–100%. |
| **Repayment frequency** | Monthly, weekly or daily |
| **Number of instalments** | 1–1,000 |
| **First repayment** | Today or later; the rest follow every month, week or day (31 Jan, 28 Feb, 31 Mar…) |
| **Note** (optional) | The rider sees it too |

- **Breakdown before saving:** the totals and every instalment (due date, principal, interest, amount), worked out by the database with the same calculation that saves the plan. The last instalment takes any rounding, so the principal adds up exactly.
- **The list** shows each plan's rider, purpose, how much is paid, the next repayment and anything overdue, with filters (Active, Overdue, Paid off, Cancelled) and search. The figures at the top: active plans, overdue, still to collect and collected.
- **Repayments are automatic.** Every 15 minutes (`collect-due-instalments`), each instalment that's due is taken from the rider's wallet, but only when the wallet holds all of it. If it doesn't, the instalment is **Overdue**, the rider is told once, and it's taken as soon as the wallet has enough; later instalments wait behind it. Each deduction shows in the rider's wallet transactions on **Earnings** (marked **Hire purchase repayment**, linking to Repayments) ("Hire purchase: Electric bike (instalment 3 of 12)") and they're notified.
- **On a plan's page:** the schedule with each instalment's status and how it was paid, the rider's wallet balance, and what paying off would cost today.
  - **Mark paid:** for one instalment paid outside the app (cash or transfer), with an optional reference and note. Nothing is taken from the wallet.
  - **Record payoff:** the rider paid the whole plan off outside the app.
  - **Cancel plan** (with a reason the rider sees): nothing more is taken; paid instalments stay paid.
  - All three are in the activity log.
- **Elsewhere in admin:** a rider's page in **Users** lists their plans; **Money → Wallets** shows what each rider has repaid next to earned and withdrawn; the **Activity log** links each hire-purchase action to its plan.
- **Withdrawals** (migration [`20261205200000_hire_purchase_withdrawals.sql`](../supabase/migrations/20261205200000_hire_purchase_withdrawals.sql)): a rider with an **overdue** repayment can't withdraw until it's paid, and the **next** repayment of each active plan stays in their wallet; they can withdraw the rest. Their Earnings page shows how much they can withdraw and why, and `request_payout` refuses anything more.
- **Progress** counts interest waived by paying off early as settled, so a paid-off plan shows 100%.
- **Paying off (liquidating):** the rider pays only the principal still owed, with no more interest. Instalments already due when they pay off are paid in full.

**Riders** on an active plan get **Repayments** in their menu (no one else sees it, and the page sends anyone else to their dashboard): each plan's purpose, total, paid, what's left, the next repayment, any overdue amount and the full schedule. Two buttons: **Repay now** pays the next instalment from their wallet (ahead of its date, or one that's overdue), and **Pay off** pays the plan off as above. A plan closes by itself once everything is paid; when a rider has no active plan left, Repayments leaves their menu.

### Business and product categories

**Admin → Verifications → Business categories.** A business category (Restaurant, Shop) has its own list of **product categories** that its vendors choose from when adding a product. A new business category needs at least one product category, and the last one can't be removed.

## Order details

`admin_order_detail()` returns everything on one page:

- **People:** customer (or, for rider requests, the recipient's name and phone), vendor and rider, each with a tap-to-call phone number.
- **Route:** pickup and drop-off addresses, directions, distance, and the note or package details.
- **Items** (customer orders only).
- **Money:** what was paid and how, then the split (expected while held, final once delivered).
- **Wallet movements** for this order.
- **Timeline:** every step with its time, including who cancelled it and why.
- **Handover codes:** status only (used, wrong tries, locked). Admins never see the digits.
- **Ratings** for this order, and every **admin action** taken on it.

Actions:

- **Cancel & refund** (any open order, with a reason). `admin_cancel_order` cancels the order and its delivery, and refunds through `refund_order`: to the customer's wallet, or to the vendor's for a rider request. The customer, vendor and rider are told "Cancelled by Cydex" with the reason.
- **Relieve or reassign the rider:** see [ORDER_FLOW.md → Admin tools](ORDER_FLOW.md#admin-tools).
- **Unlock a code** after 5 wrong tries (`admin_unlock_handover_code`).

## Manual orders (WhatsApp)

Most customers still order on WhatsApp. Those orders never pass through the app, so they were missing from the order count and revenue. **Admin → Orders → Add order manually** logs one after it's been delivered. Migration [`20261205100000_manual_orders.sql`](../supabase/migrations/20261205100000_manual_orders.sql); picking up from a customer instead of a vendor is in [`20261211100000_manual_order_customer_pickup.sql`](../supabase/migrations/20261211100000_manual_order_customer_pickup.sql).

It's a new order type, **manual log** (`orders.order_type = 'manual'`), shown with a **Manual log** badge next to Rider request and Cydex Express, and as a **Manual logs** filter on Orders and Money → Earnings. It isn't a new order: it's saved already **delivered** and **paid**, so no rider is alerted, nobody gets the usual order-status notifications, and there's nothing to cancel or refund.

| Field | |
|---|---|
| **Date of order** (and time, Nigerian time) | When it happened, today or earlier. It counts in that day's figures, not the day it was logged. Its order number carries that date too. |
| **Picked up from** | **A vendor** or **a customer**. Use a customer when there's no vendor, for example a customer asked Cydex to collect a parcel from them. |
| **Vendor** (vendor pickup) | A registered vendor (search by name, email or phone) |
| **Pickup location** (customer pickup) | Required, picked on the map. Optional name and phone of whoever handed it over. Shown as the pickup on the order page. |
| **Rider** | A registered rider |
| **Customer's phone number** | Required. The customer has no Cydex account. |
| **Customer's name** | Optional |
| **Delivery location** | Picked on the map, as in Request Rider, with optional directions |
| **Delivery fee** | Required. What the customer paid for delivery. With no commission, the rider gets all of it. |
| **Cydex commission from rider** | Optional (₦0 today). Cydex's cut of the delivery fee. |
| **Service charge from customer** | Optional (₦0 today) |
| **Items value** | Optional, vendor pickup only. What the customer paid for the items through Cydex. Leave empty when they paid the vendor directly. |
| **Cydex commission from vendor** | Optional, vendor pickup only. Cydex's cut of the items. |
| **Note** | Optional, e.g. what was delivered |

All amounts are typed in naira, not percentages. A breakdown beside the form shows what the customer paid, what the vendor and rider got and what Cydex kept. The database checks it again (a commission can't be more than what it's taken from, and the date can't be in the future).

**Wallets: off unless ticked.** Under **Wallets** there's one box for the vendor and one for the rider, both unticked by default (a customer pickup has only the rider's):

| | Unticked (default) | Ticked |
|---|---|---|
| **Their wallet** | Nothing added: they were paid outside the app | What they got is added: the vendor's as a **sale**, the rider's as a **delivery earning** ("Delivery for WhatsApp order ORD-… (12 Nov 2026)") |
| **Do they see the order?** | No. It counts for Cydex only. | Yes: in their Orders (vendors, marked **WhatsApp order**) or deliveries (riders), in their wallet transactions and in their figures (vendor sales stats, rider trip count) |
| **Notified?** | No | Yes: "Order added to your wallet" / "Earning added to your wallet" |

Each box can be ticked on its own. A box can't be ticked when there's nothing to credit (no items value for the vendor; ₦0 left for the rider). Money credited this way can be withdrawn like any other, and a rider's credit can go to an overdue hire-purchase instalment.

**What it doesn't count towards:** rewards, rider challenges and referral goals (they're for orders placed in the app), vendor and rider fulfilment rates on the Metrics page, and stuck-order alerts.

**On the order's page:** the customer's phone, the vendor and rider, the drop-off, what was paid ("Paid outside the app"), the split, which wallets were credited, and **Logged manually by** in the timeline. There are no handover codes.

**Remove** (with a reason): for an order logged by mistake. It comes off the orders list and the figures. If a wallet was credited, the money is taken back first, shown in their transactions as "Removed: WhatsApp order ORD-… (reason)", and they're told why. If they've already withdrawn or spent it, it can't be removed until that's sorted out with them. To correct a manual log, remove it and log it again.

Logging and removing are both in the activity log.

## Users

- **View details:** click a name (or **View details** in the row menu) to open **/admin/users/:id**, loaded by `admin_user_detail`. It shows the account and sign-up details, referral info, default address, what a vendor or rider entered at onboarding (verification, opening hours), and activity: products and orders for vendors, deliveries and earnings for riders, orders for customers.
- **Suspend a customer** (with a reason): `admin_set_customer_suspended`. They see an **Account suspended** screen with the reason, get a notification and an email, and the database refuses new orders from them. **Reinstate** lifts it.
- **Vendors and riders** are suspended through Verifications, so their store or deliveries stop too.
- **Edit name and phone** for anyone.
- **Register vendor or rider** (**/admin/users/new**, migration [`20261205300000_admin_register.sql`](../supabase/migrations/20261205300000_admin_register.sql)): their sign-up details (name or store name, email, phone, address) and everything onboarding asks for, in one form. Vendors: business category, logo (banner optional), opening hours and preparation time, registered business and licence. Riders: vehicle type with its colour, photo and registration where that type needs them, and a government ID.
  - Files upload into the admin's own folder first. The `admin-register` Edge Function checks everything (`admin_register_check`), creates the account as a normal sign-up, so Supabase sends its usual **"confirm your email"** email, moves the files into their folder and saves the onboarding (`admin_register_complete`). If any step fails, the account is deleted and the files go back, so the form can be fixed and sent again.
  - The email's link opens **/auth/set-password**: they choose a password and land on their dashboard. No onboarding, nothing in Verifications.
  - **Riders**, and **vendors with a licence**, are verified straight away. **Vendors without a licence** are live as unverified (no badge), like a vendor who signs up without one; they can apply later from Settings → Get verified.
  - It's in the activity log. If the link expires, they use **Forgot password** on the login page.
- **Invite an admin:** enter their name and email (one that doesn't already have a Cydex account).
  - The `admin-team` Edge Function sends Supabase's invite email and makes the new account an admin.
  - The link opens **/auth/set-password**, where they choose a password and land in the admin dashboard. After that they log in normally.
  - Sign-up itself can never create an admin.
- **Resend an invite** (it replaces the old link), **cancel an invite**, or **remove admin access**. A removed admin keeps their login as a regular customer. You can't remove yourself or the last admin.

## Reviews

**Hide** a review with a reason (`admin_set_review_hidden`):

- It stays in the database.
- Only its author and admins can see it.
- It no longer counts in the vendor's or rider's average.

**Show** reverses this.

## Emails

The **Emails** page lists `email_outbox`, failed emails first. **Retry** (`admin_retry_email`) puts a failed email back in the queue; `send-emails` sends it within a minute.

## Activity log

Every admin action is written to `audit_logs` with the admin, what they did, the target and the reason or values. This covers verification decisions, cancellations, relieving and reassigning riders, unlocking codes, approving and rejecting withdrawals, pricing changes, suspensions, hiding reviews, email retries, admin invites, vendors and riders registered by an admin, hire-purchase plans (set up, instalment marked paid, payoff recorded, cancelled) and manual orders (logged, removed). Each links to its order or plan, except a removed manual order, which no longer exists.

## Deploying

```
npx -y supabase@2.118.0 db push --linked
npx -y supabase@2.118.0 functions deploy squad-payout admin-team admin-register send-push
```

In Supabase → Authentication → URL Configuration, add `https://<domain>/auth/set-password` to the redirect URLs. Invites, vendors and riders registered by an admin, and password resets all land there.
