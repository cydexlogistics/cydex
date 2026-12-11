import { useQuery } from '@tanstack/react-query';
import {
  AlertTriangle, Ban, Bike, CheckCircle2, ClipboardList, Clock, CreditCard, Package, RotateCw, ShieldCheck, Store,
  Truck, Undo2, Users, Zap, type LucideIcon,
} from 'lucide-react';
import { Button } from '@/components/ui/button';
import { Card, CardContent } from '@/components/ui/card';
import { Skeleton } from '@/components/ui/skeleton';
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from '@/components/ui/table';
import { supabase } from '@/integrations/supabase/client';
import { percentChange, type MetricsRanges } from '@/lib/metricsPeriod';
import { MetricCard, MetricCardSkeleton, Section, type MetricId } from './MetricsParts';

// Shape returned by public.admin_platform_metrics (supabase/migrations/20261211200000_platform_metrics.sql)
type OrderType = 'customer' | 'manual' | 'express' | 'rider_request';
type Role = 'customer' | 'vendor' | 'rider';
interface PlatformWindow {
  orders: { placed: number; paid: number; pending: number; delivered: number; cancelled: number; refunded: number };
  by_type: Record<OrderType, { placed: number; paid: number; delivered: number }>;
  users: Record<Role, { signed_up: number; verified: number; pending: number }>;
  vehicles: { key: string; name: string; deliveries: number; riders: number }[];
}
interface PlatformResponse { current: PlatformWindow; previous: PlatformWindow | null }

const ORDER_TYPES: { type: OrderType; label: string; hint: string; icon: LucideIcon }[] = [
  { type: 'customer', label: 'Direct orders', hint: 'Placed by customers in the app', icon: Package },
  { type: 'manual', label: 'Manual logs', hint: 'WhatsApp orders logged by an admin', icon: ClipboardList },
  { type: 'express', label: 'Cydex Express', hint: 'Packages sent by customers', icon: Zap },
  { type: 'rider_request', label: 'Rider requests', hint: 'Riders booked by vendors', icon: Truck },
];

const ROLES: { role: Role; label: string; icon: LucideIcon; verified: string }[] = [
  { role: 'customer', label: 'Customers', icon: Users, verified: 'confirmed their email' },
  { role: 'vendor', label: 'Vendors', icon: Store, verified: 'verified' },
  { role: 'rider', label: 'Riders', icon: Bike, verified: 'verified' },
];

const n = (v: number | null | undefined) => (v == null ? '—' : Number(v).toLocaleString());
const share = (part: number, whole: number) => (whole > 0 ? `${((part / whole) * 100).toFixed(1)}%` : '—');

// Admin -> Metrics -> Overview: orders, order types, sign-ups and vehicles for the period
const PlatformMetrics = ({ ranges }: { ranges: MetricsRanges }) => {
  const { data, isLoading, isError, error, refetch, isFetching } = useQuery({
    queryKey: ['admin-platform-metrics', ranges.current.start, ranges.current.end],
    placeholderData: (previous) => previous,
    staleTime: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('admin_platform_metrics', {
        p_end: ranges.current.end,
        p_start: ranges.current.start ?? undefined,
        p_prev_start: ranges.previous?.start ?? undefined,
        p_prev_end: ranges.previous?.end ?? undefined,
      });
      if (error) throw error;
      return data as unknown as PlatformResponse;
    },
  });

  if (isError) {
    return (
      <Card className="border-destructive/40">
        <CardContent className="flex flex-col items-start gap-3 p-6 sm:flex-row sm:items-center sm:justify-between">
          <div className="flex items-start gap-3">
            <AlertTriangle className="mt-0.5 h-5 w-5 shrink-0 text-destructive" />
            <div>
              <p className="font-medium">Couldn't load metrics</p>
              <p className="text-sm text-muted-foreground">{(error as Error)?.message ?? 'Something went wrong.'}</p>
            </div>
          </div>
          <Button variant="outline" size="sm" onClick={() => refetch()} disabled={isFetching}>
            <RotateCw className="mr-1.5 h-4 w-4" /> Retry
          </Button>
        </CardContent>
      </Card>
    );
  }
  if (isLoading || !data) return <Loading />;

  const cur = data.current;
  const prev = data.previous;
  const hasComparison = !!ranges.previous;
  const change = (c: number, p: number | undefined) => percentChange(c, p, hasComparison);
  const o = cur.orders;
  const totalDeliveries = cur.vehicles.reduce((sum, v) => sum + Number(v.deliveries), 0);

  const orderCards: { metric: MetricId; key: keyof PlatformWindow['orders']; label: string; icon: LucideIcon; hint: string }[] = [
    { metric: 'orders_placed', key: 'placed', label: 'Orders placed', icon: Package, hint: 'Every order started in the period, paid or not' },
    { metric: 'orders_paid', key: 'paid', label: 'Paid', icon: CreditCard, hint: `${share(o.paid, o.placed)} of orders placed, including ones refunded later` },
    { metric: 'orders_pending', key: 'pending', label: 'Pending payment', icon: Clock, hint: `${share(o.pending, o.placed)} of orders placed: started but not paid` },
    { metric: 'orders_delivered', key: 'delivered', label: 'Delivered', icon: CheckCircle2, hint: `${share(o.delivered, o.paid)} of paid orders` },
    { metric: 'orders_cancelled', key: 'cancelled', label: 'Cancelled', icon: Ban, hint: 'Cancelled, or rejected by the vendor' },
    { metric: 'orders_refunded', key: 'refunded', label: 'Refunded', icon: Undo2, hint: 'Paid, then refunded' },
  ];

  return (
    <div className={isFetching ? 'space-y-6 opacity-70 transition-opacity' : 'space-y-6'}>
      <Section title="Orders" description="Orders placed in the period, by where they are now. A manual log counts on the date the order happened.">
        <div className="grid grid-cols-2 gap-3 lg:grid-cols-3 xl:grid-cols-6">
          {orderCards.map((c) => (
            <MetricCard key={c.key} metric={c.metric} label={c.label} icon={c.icon} hint={c.hint}
              value={n(o[c.key])} change={change(o[c.key], prev?.orders[c.key])} />
          ))}
        </div>
      </Section>

      <Section title="Orders by type" description="Where the orders placed in the period came from. The badge compares orders placed.">
        <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
          {ORDER_TYPES.map(({ type, label, hint, icon }) => {
            const t = cur.by_type[type];
            return (
              <MetricCard key={type} metric={`type_${type}` as MetricId} label={label} icon={icon}
                value={n(t.placed)}
                hint={<>{hint}<br />{n(t.paid)} paid · {n(t.delivered)} delivered · {share(t.placed, o.placed)} of all orders</>}
                change={change(t.placed, prev?.by_type[type].placed)} />
            );
          })}
        </div>
      </Section>

      <Section title="Users onboarded" description="People who signed up in the period, and how many of them are verified now. Customers count as verified once they confirm their email.">
        <div className="grid gap-3 sm:grid-cols-3">
          {ROLES.map(({ role, label, icon, verified }) => {
            const u = cur.users[role];
            return (
              <MetricCard key={role} metric={`signups_${role}` as MetricId} label={`${label} signed up`} icon={icon}
                value={<>{n(u.signed_up)} <span className="text-base font-medium text-muted-foreground">· {n(u.verified)} {role === 'customer' ? 'confirmed' : 'verified'}</span></>}
                hint={<>
                  <ShieldCheck className="mr-1 inline h-3 w-3" />{share(u.verified, u.signed_up)} {verified}
                  {role !== 'customer' && u.pending > 0 && ` · ${n(u.pending)} waiting for review`}
                </>}
                change={change(u.signed_up, prev?.users[role].signed_up)} />
            );
          })}
        </div>
      </Section>

      <Section title="Vehicles used" description="Orders delivered in the period, by the rider's vehicle at the time.">
        <Card>
          <CardContent className="p-0">
            {cur.vehicles.length === 0 ? (
              <p className="p-6 text-center text-sm text-muted-foreground">No orders delivered in this period.</p>
            ) : (
              <Table>
                <TableHeader>
                  <TableRow>
                    <TableHead>Vehicle</TableHead>
                    <TableHead className="text-right">Deliveries</TableHead>
                    <TableHead className="text-right">Share</TableHead>
                    <TableHead className="text-right">Riders</TableHead>
                    <TableHead className="hidden text-right sm:table-cell">vs last period</TableHead>
                  </TableRow>
                </TableHeader>
                <TableBody>
                  {cur.vehicles.map((v) => {
                    const before = prev ? Number(prev.vehicles.find((p) => p.key === v.key)?.deliveries ?? 0) : undefined;
                    const c = change(Number(v.deliveries), before);
                    return (
                      <TableRow key={v.key}>
                        <TableCell className="font-medium">{v.name}</TableCell>
                        <TableCell className="text-right tabular-nums">{n(v.deliveries)}</TableCell>
                        <TableCell className="text-right tabular-nums">
                          <div className="flex items-center justify-end gap-2">
                            <div className="hidden h-1.5 w-20 overflow-hidden rounded-full bg-muted sm:block">
                              <div className="h-full rounded-full bg-primary" style={{ width: share(Number(v.deliveries), totalDeliveries) }} />
                            </div>
                            {share(Number(v.deliveries), totalDeliveries)}
                          </div>
                        </TableCell>
                        <TableCell className="text-right tabular-nums">{n(v.riders)}</TableCell>
                        <TableCell className="hidden text-right text-xs tabular-nums text-muted-foreground sm:table-cell">{c.text}</TableCell>
                      </TableRow>
                    );
                  })}
                  <TableRow className="font-semibold">
                    <TableCell>Total</TableCell>
                    <TableCell className="text-right tabular-nums">{n(totalDeliveries)}</TableCell>
                    <TableCell className="text-right">100%</TableCell>
                    <TableCell />
                    <TableCell className="hidden sm:table-cell" />
                  </TableRow>
                </TableBody>
              </Table>
            )}
          </CardContent>
        </Card>
      </Section>
    </div>
  );
};

const Loading = () => (
  <div className="space-y-6" aria-busy="true" aria-label="Loading metrics">
    {[6, 4, 3].map((count, i) => (
      <div key={i} className="space-y-2">
        <Skeleton className="h-5 w-40" />
        <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
          {Array.from({ length: count }, (_, j) => <MetricCardSkeleton key={j} />)}
        </div>
      </div>
    ))}
    <Skeleton className="h-48 w-full" />
  </div>
);

export default PlatformMetrics;
