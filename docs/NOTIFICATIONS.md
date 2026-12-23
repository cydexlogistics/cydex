# Notification Settings and Push

How users choose between email and push, and how push notifications are delivered. As of October 2026. For what triggers each notification, see [ORDER_FLOW.md → Notifications](ORDER_FLOW.md#notifications).

Database: migration [`20261007100000_notification_settings_and_push.sql`](../supabase/migrations/20261007100000_notification_settings_and_push.sql).

## Settings

Every user has two switches. Customers find them in Profile → Preferences, vendors in Settings → Preferences, and riders in Profile → Personal.

| Setting | Default | Effect |
|---|---|---|
| **Email notifications** | On, for every new account | Off: nothing is queued in `email_outbox` for them (welcome, payment, refund, verification emails) |
| **Push notifications on this device** | Off | On: notifications also arrive as browser/phone notifications, even with Cydex closed |

- **In-app notifications are always on.**
- **Notifications page:** the page for each role shows **Allow push notifications** until push is on for that device.
- **Vendors:** see a reminder banner on every dashboard page until push is on: "Turn on push notifications so you don't miss customer orders". It's a reminder, never a block.
- **Riders:** the same banner: "Turn on push notifications to hear about orders near you, even when you're offline". New-order alerts reach riders who are offline too (see [ORDER_FLOW.md → Statuses](ORDER_FLOW.md#statuses)), but only on devices with push on.

## Where push works

- **Android, Windows, Mac and Linux:** Chrome, Edge, Firefox, and Safari on Mac.
- **iPhone and iPad:** only once Cydex is **added to the Home Screen** and opened from there. The app explains this instead of offering a switch that can't work.
- **Blocked notifications:** if someone denied the browser's prompt, the app tells them to allow notifications in their browser settings.

## How it works

1. **Turning push on:** the browser asks permission. The service worker `public/sw.js` is already registered on every visit (see `docs/INSTALLABLE_APP.md`), so the app just saves the device's subscription with `register_push_subscription`. The subscription is stored in `push_subscriptions`, one row per browser or device.
2. **Sending:** every new row in `notifications` calls the `send-push` Edge Function through `pg_net`, for users with push on.
3. **Delivery:** `send-push` reads the notification itself and sends it once (`notifications.push_sent_at`) to that user's devices. It removes subscriptions that browsers report as expired.
4. **Tapping it:** opens the matching order page (including a WhatsApp order credited to a vendor or rider), **Repayments** for a rider's hire-purchase notices, or the Notifications page.

A push that can't be sent never blocks the notification itself.

### Mobile apps

The Cydex Rider, Vendor and Customer apps (the `cydex-mobile` repo) use the Expo push service instead of Web Push.

1. **Turning push on:** the app asks the phone's permission, gets an Expo push token and saves it with `register_push_token`. That stores it in `mobile_push_tokens` (one row per app install, moved to whoever signs in on that phone) and turns push on for the account. Logging out removes the phone's token.
2. **Sending:** the same triggers call `send-push`, which sends to the user's browsers and phones together, at the loudness in [Sound → Mobile apps](#mobile-apps-1). Tokens the Expo service reports as `DeviceNotRegistered` (the app was uninstalled) are removed.
3. **Tapping it:** the push carries `type`, `order_id` and `notification_id` (or `chat_id` for support), and the app opens the matching screen.

**Announcements:** admins can send their own notifications and emails to customers, vendors or riders, everywhere or near a place, from **Admin → Broadcasts** ([ADMIN.md → Broadcasts](ADMIN.md#broadcasts)). They arrive like any other notification and respect the same two switches.

### Badge on the app icon

The installed app's icon shows the number of unread notifications. It's set while the app is open and again by the service worker whenever a push arrives. Phones only show numbers, so it stops at **9** (the app itself shows "9+"). It clears when everything is read. It works where the browser supports app badges: installed apps on Android, Windows and Mac, and on iPhone once added to the Home Screen with notifications allowed.

## Sound

- **App open:** a short chime plays with the pop-up ([`src/lib/notificationSound.ts`](../src/lib/notificationSound.ts)). Urgent notifications get a longer chime:
  - **Customers:** your rider is around; for Cydex Express, your rider is here at the pickup point
  - **Vendors:** new order, rider is here (at the store to collect)
  - **Riders:** order nearby, incoming order (someone is about to order and no rider is online), order assigned by an admin
  - **Admins:** withdrawal to approve, verification to review

  Browsers only allow sound after the person has tapped the page once, so there's no chime before then. The push notification shown at the same time is silent, so there's no double sound.
- **App closed:** the phone plays its **own** notification sound. Browsers don't let a website choose the sound; the mobile apps have their own (below). Android also vibrates: a longer pattern for urgent ones, which stay on screen until tapped. iPhones ignore vibration and use their own settings.
### Mobile apps

The apps have their own sounds, so they can be much louder than the web. The three levels are in `send-push` and in the app's `src/features/notifications/alert-levels.ts`; keep them in step. The sound files are made by the app's `scripts/make-sounds.py` from the same beeps as the web.

| Level | Types | Sound | Android | iPhone |
|---|---|---|---|---|
| **New order** | `order_nearby`, `incoming_order`, `assigned_by_admin` (riders), `new_order` (vendors) | The web's alarm, **20 seconds** (`order_alert.wav`) | "New orders" channel on the **alarm** stream, so it plays at alarm volume even with notification sounds turned down. Buzzes for the 20 seconds. | Time-sensitive, so it breaks through Focus modes |
| **Urgent** | `rider_arrived`, `rider_at_vendor`, `rider_at_pickup`, `support_message` | 5-second alarm (`alert.wav`) | "Needs attention now" channel | Time-sensitive |
| **Everything else** | | Short chime (`chime.wav`) | "Updates" channel | Normal |

- **Stops when the app is opened:** a new-order alert keeps ringing for up to 20 seconds. Tapping it, or opening the app any other way, clears it from the notification shade, which stops the sound.
- **Never stale:** new-order pushes expire after 5 minutes, so a phone that was off or out of signal doesn't ring later for an order that's already gone.
- **App open:** the app plays the same sounds itself (the system's are off while it's open), whether or not push is on for that phone. A new order's pop-up stays up and rings for the 20 seconds until it's tapped (opens the order) or closed with ✕. This plays even with the iPhone's silent switch on, at media volume.
- **Limits:**
  - **Silent switch (iPhone, app closed):** iPhones mute notification sounds when the switch is on silent. Only Apple's **Critical Alerts** ignore it, and they need Apple's approval for the app.
  - **Do Not Disturb (Android):** the "New orders" channel asks to override it, but Android only allows that once the person turns on **Override Do Not Disturb** for the channel in the phone's settings.
  - **Changing a sound later:** on Android a channel keeps the sound it was created with, so a new sound needs a new channel id, in both the app and `send-push`.

- **No sound?** Check the phone isn't on silent or Do Not Disturb, and that Cydex's notifications aren't muted in the phone's settings (Android: Settings → Apps → Cydex or Chrome → Notifications; iPhone: Settings → Notifications → Cydex).

## Support chat

Support chat messages ([ADMIN.md → Support](ADMIN.md#support)) alert people the same way, but they are **not notifications**: they never appear on the Notifications page or count towards its unread number or the app icon's badge. The number shows on **Support** in the menu instead (and on **More** in the installed app's tab bar).

- **Who gets each message:** a customer's, vendor's or rider's message goes to the admin handling the chat, or to every admin while it's waiting. The admin's replies, and the chat being picked up or ended, go to the person. A transferred chat alerts the admin it went to.
- **Push:** each new row in `support_messages` calls the same `send-push` function (`push_new_support_message` trigger), for people with push on. People see the admin's first name ("Tobi from Cydex Support"); admins see the person's name and whether they're a customer, vendor or rider. Tapping it opens the chat. On the phone, a chat's newer message replaces its older one.
- **App open:** the normal chime and a pop-up with **Open**. The pop-up is skipped when that chat is already on screen; the chime still plays.

## Setup (once per Supabase project)

- **VAPID keys:** the standard Web Push signing keys, generated with `npx web-push generate-vapid-keys`.
  - The public key goes in `VITE_VAPID_PUBLIC_KEY`.
  - Both keys go in the function secrets:
    ```
    npx supabase secrets set VAPID_PUBLIC_KEY=... VAPID_PRIVATE_KEY=... VAPID_SUBJECT=mailto:you@your-domain
    ```
  - Never put the private key in a `VITE_` variable.
- **Deploy:** `npx supabase functions deploy send-push`
- **Functions URL:** `app_config.functions_url` must point at the project's functions, `https://<project-ref>.supabase.co/functions/v1`. It's set for the current project; change it on a new one.
