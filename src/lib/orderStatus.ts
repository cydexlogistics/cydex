// Order statuses, in the order an order moves through them.
// The database is the source of truth (docs/ORDER_FLOW.md); every change goes
// through one of the actions in src/services/orderActions.ts.
export const ORDER_STATUSES = [
  'pending',
  'accepted',
  'ready_for_pickup',
  'rider_assigned',
  'picking_up',
  'at_vendor',
  'out_for_delivery',
  'arrived',
  'delivered',
  'cancelled',
  'rejected',
] as const;

export type OrderStatus = (typeof ORDER_STATUSES)[number];

const LABELS: Record<OrderStatus, string> = {
  pending: 'Pending',
  accepted: 'Accepted',
  ready_for_pickup: 'Ready for pickup',
  rider_assigned: 'Rider assigned',
  picking_up: 'Rider heading to vendor',
  at_vendor: 'Rider at the vendor',
  out_for_delivery: 'Out for delivery',
  arrived: 'Rider is around',
  delivered: 'Delivered',
  cancelled: 'Cancelled',
  rejected: 'Rejected',
};

export const orderStatusLabel = (status: string) =>
  LABELS[status as OrderStatus] ?? status.replace(/_/g, ' ');

// Between the vendor accepting and delivery
export const IN_PROGRESS_STATUSES: OrderStatus[] = [
  'accepted', 'ready_for_pickup', 'rider_assigned', 'picking_up', 'at_vendor', 'out_for_delivery', 'arrived',
];
// A rider has the order (or is on the way to collect it)
export const RIDER_ACTIVE_STATUSES: OrderStatus[] = ['rider_assigned', 'picking_up', 'at_vendor', 'out_for_delivery', 'arrived'];
// A rider has accepted but not collected it yet (the pickup code is in use)
export const AWAITING_PICKUP_STATUSES: OrderStatus[] = ['rider_assigned', 'picking_up', 'at_vendor'];
// Open to riders while no rider has it: a customer order from the moment the
// vendor accepts (the vendor may still be preparing it), an Express delivery
// or rider request once it's live
export const OPEN_TO_RIDERS_STATUSES: OrderStatus[] = ['accepted', 'ready_for_pickup'];
// The rider has the package (pickup done, not yet handed over)
export const ON_THE_WAY_STATUSES: OrderStatus[] = ['out_for_delivery', 'arrived'];
export const CLOSED_STATUSES: OrderStatus[] = ['delivered', 'cancelled', 'rejected'];

export type StatusTone = 'waiting' | 'active' | 'done' | 'stopped';

export const orderStatusTone = (status: string): StatusTone => {
  if (status === 'delivered') return 'done';
  if (status === 'cancelled' || status === 'rejected') return 'stopped';
  if (status === 'pending') return 'waiting';
  return 'active';
};

// Customers can cancel until the vendor accepts; a Cydex Express delivery
// until a rider accepts it
export const customerCanCancel = (status: string, order?: { order_type?: string | null; rider_id?: string | null }) =>
  order?.order_type === 'express'
    ? ['pending', 'ready_for_pickup'].includes(status) && !order.rider_id
    : status === 'pending';
// Vendors can reject until a rider accepts
export const vendorCanReject = (order: { status: string; rider_id?: string | null }) =>
  ['pending', 'accepted', 'ready_for_pickup'].includes(order.status) && !order.rider_id;

// Vendors mark an order ready once it's prepared. Delivery orders: any time
// after accepting until the rider collects it (it only tells the rider; the
// status doesn't change). Collection orders: accepted -> ready_for_pickup.
export const vendorCanMarkReady = (order: {
  status: string; order_type?: string | null; delivery_type?: string | null; ready_for_pickup_at?: string | null;
}) =>
  order.delivery_type === 'pickup'
    ? order.status === 'accepted'
    : order.order_type === 'customer' && !order.ready_for_pickup_at
      && ['accepted', ...AWAITING_PICKUP_STATUSES].includes(order.status);

// A customer order the vendor hasn't marked ready yet (riders can accept it
// while it's prepared)
export const stillPreparing = (order?: { order_type?: string | null; ready_for_pickup_at?: string | null } | null) =>
  order?.order_type === 'customer' && !order.ready_for_pickup_at;

// A rider's deliveries row moves alongside the order: deliveries.status -> orders.status
export const orderStatusForDelivery = (deliveryStatus: string): string =>
  ({ accepted: 'rider_assigned', picking_up: 'picking_up', picked_up: 'out_for_delivery', delivering: 'out_for_delivery' } as Record<string, string>)[
    deliveryStatus
  ] ?? deliveryStatus;

// What each kind of order is called in admin lists and exports
export const ORDER_TYPE_LABELS: Record<string, string> = {
  customer: 'Customer order',
  rider_request: 'Rider request',
  express: 'Cydex Express',
  // Orders taken on WhatsApp, logged by an admin after delivery
  manual: 'Manual log',
};
