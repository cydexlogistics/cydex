import { useState } from 'react';
import { Link, useParams } from 'react-router-dom';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { format } from 'date-fns';
import { ArrowLeft, Ban, CheckCircle2, HandCoins, Loader2 } from 'lucide-react';
import { toast } from 'sonner';
import AdminPage from '@/components/admin/AdminPage';
import ReasonDialog from '@/components/admin/ReasonDialog';
import RepaymentSchedule from '@/components/hire-purchase/RepaymentSchedule';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card, CardContent, CardHeader, CardTitle } from '@/components/ui/card';
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import { Progress } from '@/components/ui/progress';
import { Textarea } from '@/components/ui/textarea';
import { supabase } from '@/integrations/supabase/client';
import { errorMessage } from '@/lib/address';
import { FREQUENCIES, INTEREST_TYPES, PLAN_STATUS, describeInterest, settledShare, type HirePurchasePlan, type Instalment } from '@/lib/hirePurchase';
import { formatNaira } from '@/lib/pricing';
import { cn } from '@/lib/utils';

type Detail = HirePurchasePlan & { wallet_balance: number };

const day = (d: string) => format(new Date(`${d}T12:00:00`), 'd MMM yyyy');
const when = (d: string | null | undefined) => (d ? format(new Date(d), 'd MMM yyyy, HH:mm') : '–');

const Field = ({ label, value }: { label: string; value?: React.ReactNode }) => (
  <div className="flex justify-between gap-4 border-b py-1.5 text-sm last:border-0">
    <span className="shrink-0 text-muted-foreground">{label}</span>
    <span className="min-w-0 break-words text-right font-medium">{value ?? '–'}</span>
  </div>
);

const Stat = ({ label, value, hint, danger }: { label: string; value: React.ReactNode; hint?: string; danger?: boolean }) => (
  <div className={cn('rounded-lg border p-3', danger && 'border-red-500/40 bg-red-500/5')}>
    <p className="text-xs text-muted-foreground">{label}</p>
    <p className={cn('mt-0.5 break-words text-lg font-bold sm:text-xl', danger && 'text-red-700 dark:text-red-400')}>{value}</p>
    {hint && <p className="text-xs text-muted-foreground">{hint}</p>}
  </div>
);

// A payment made outside the app: one instalment, or paying the plan off
type Recording = { kind: 'instalment'; instalment: Instalment } | { kind: 'payoff' };

const RecordPaymentDialog = ({
  recording, plan, onClose, onDone,
}: { recording: Recording | null; plan: Detail; onClose: () => void; onDone: () => void }) => {
  const [reference, setReference] = useState('');
  const [note, setNote] = useState('');
  const [confirmed, setConfirmed] = useState(false);
  const [saving, setSaving] = useState(false);
  const amount = recording?.kind === 'instalment' ? Number(recording.instalment.amount) : Number(plan.payoff_amount);

  const close = () => {
    if (saving) return;
    setReference(''); setNote(''); setConfirmed(false);
    onClose();
  };

  const submit = async () => {
    if (!recording) return;
    setSaving(true);
    const { error } = recording.kind === 'instalment'
      ? await supabase.rpc('admin_mark_instalment_paid', {
        p_instalment_id: recording.instalment.id, p_reference: reference.trim() || undefined, p_note: note.trim() || undefined,
      })
      : await supabase.rpc('admin_record_hire_purchase_payoff', {
        p_plan_id: plan.id, p_reference: reference.trim() || undefined, p_note: note.trim() || undefined,
      });
    setSaving(false);
    if (error) return toast.error(errorMessage(error, 'Could not record the payment'));
    toast.success(recording.kind === 'instalment' ? 'Instalment marked as paid' : 'Payoff recorded, plan closed');
    setReference(''); setNote(''); setConfirmed(false);
    onDone();
  };

  return (
    <Dialog open={!!recording} onOpenChange={(o) => !o && close()}>
      <DialogContent className="max-w-md">
        <DialogHeader>
          <DialogTitle>
            {recording?.kind === 'instalment' ? `Mark instalment ${recording.instalment.instalment_no} as paid` : 'Record a payoff'}
          </DialogTitle>
          <DialogDescription>
            {recording?.kind === 'instalment'
              ? `For a payment ${plan.rider_name ?? 'the rider'} made outside the app (cash or bank transfer). Nothing is taken from their wallet.`
              : `${plan.rider_name ?? 'The rider'} paid the whole plan off outside the app. Instalments already due count in full; later ones are principal only, with their interest waived. Nothing is taken from their wallet, and the plan closes.`}
          </DialogDescription>
        </DialogHeader>
        <div className="space-y-3">
          <div className="rounded-md bg-muted/50 p-3">
            <p className="text-xs text-muted-foreground">{recording?.kind === 'instalment' ? `Due ${day(recording.instalment.due_date)}` : 'Amount to have received'}</p>
            <p className="text-xl font-bold">{formatNaira(amount)}</p>
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="hp-ref">Reference (optional)</Label>
            <Input id="hp-ref" value={reference} onChange={(e) => setReference(e.target.value)} placeholder="e.g. the bank transfer reference" />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="hp-pay-note">Note (optional)</Label>
            <Textarea id="hp-pay-note" rows={2} value={note} onChange={(e) => setNote(e.target.value)} placeholder="e.g. Paid in cash at the office" />
          </div>
          <label className="flex items-start gap-2 text-sm">
            <input type="checkbox" className="mt-0.5" checked={confirmed} onChange={(e) => setConfirmed(e.target.checked)} />
            I've confirmed Cydex received {formatNaira(amount)}.
          </label>
        </div>
        <DialogFooter>
          <Button variant="outline" onClick={close} disabled={saving}>Cancel</Button>
          <Button onClick={submit} disabled={!confirmed || saving}>
            {saving && <Loader2 className="mr-2 h-4 w-4 animate-spin" />} Mark as paid
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
};

// Admin: one hire purchase plan, its schedule and what's been paid
const AdminHirePurchaseDetail = () => {
  const { id = '' } = useParams();
  const queryClient = useQueryClient();
  const [recording, setRecording] = useState<Recording | null>(null);
  const [cancelling, setCancelling] = useState(false);

  const { data: plan, isLoading, error } = useQuery({
    queryKey: ['admin-hire-purchase', id],
    refetchInterval: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('admin_hire_purchase_detail', { p_id: id });
      if (error) throw error;
      return data as unknown as Detail;
    },
  });

  const refresh = () => {
    queryClient.invalidateQueries({ queryKey: ['admin-hire-purchase', id] });
    queryClient.invalidateQueries({ queryKey: ['admin-hire-purchases'] });
    queryClient.invalidateQueries({ queryKey: ['admin-hire-purchase-summary'] });
  };

  const back = (
    <Button asChild variant="ghost" size="sm" className="-ml-2 w-fit">
      <Link to="/admin/hire-purchase"><ArrowLeft className="mr-1 h-4 w-4" /> All plans</Link>
    </Button>
  );

  if (isLoading || !plan) {
    return (
      <AdminPage title="Hire-purchase" icon={HandCoins}>
        {back}
        {error ? <p className="text-destructive">{errorMessage(error, 'Could not load this plan')}</p>
          : <div className="space-y-3">{[0, 1, 2].map((i) => <div key={i} className="h-32 animate-pulse rounded-lg bg-muted" />)}</div>}
      </AdminPage>
    );
  }

  const active = plan.status === 'active';
  const status = PLAN_STATUS[plan.status];
  const paidShare = settledShare(plan);
  const next = plan.instalments.find((i) => i.status === 'pending' || i.status === 'overdue');

  return (
    <AdminPage
      title={<span className="min-w-0 break-words">{plan.purpose}</span>}
      icon={HandCoins}
      description={<>For <Link to={`/admin/users/${plan.rider_id}`} className="text-primary hover:underline">{plan.rider_name || 'Unnamed rider'}</Link> · set up {format(new Date(plan.created_at), 'd MMM yyyy')}</>}
      actions={active && (
        <div className="flex flex-wrap gap-2">
          <Button variant="outline" onClick={() => setRecording({ kind: 'payoff' })}>
            <CheckCircle2 className="mr-1.5 h-4 w-4" /> Record payoff
          </Button>
          <Button variant="outline" className="text-destructive hover:text-destructive" onClick={() => setCancelling(true)}>
            <Ban className="mr-1.5 h-4 w-4" /> Cancel plan
          </Button>
        </div>
      )}
    >
      {back}
      <div className="flex flex-wrap items-center gap-2">
        <Badge variant="outline" className={cn('border-transparent', status?.className)}>{status?.label ?? plan.status}</Badge>
        {active && plan.overdue_count > 0 && (
          <Badge variant="outline" className="border-transparent bg-red-100 text-red-800 dark:bg-red-500/15 dark:text-red-300">
            {plan.overdue_count} overdue
          </Badge>
        )}
      </div>
      {plan.status === 'cancelled' && plan.cancel_reason && (
        <p className="rounded-md border p-3 text-sm"><span className="font-medium">Cancelled {when(plan.cancelled_at)}:</span> {plan.cancel_reason}</p>
      )}

      <div className="grid grid-cols-2 gap-3 md:grid-cols-3 lg:grid-cols-6">
        <Stat label="Total to repay" value={formatNaira(Number(plan.total_amount))} hint={`${formatNaira(Number(plan.principal))} + ${formatNaira(Number(plan.total_interest))} interest`} />
        <Stat label="Paid" value={formatNaira(Number(plan.paid_amount))} hint={`${plan.paid_count} of ${plan.instalment_count} instalments${Number(plan.interest_waived) > 0 ? ` · ${formatNaira(Number(plan.interest_waived))} interest waived` : ''}`} />
        <Stat label="Left on schedule" value={formatNaira(Number(plan.outstanding))} />
        <Stat label="Overdue" value={formatNaira(Number(plan.overdue_amount))} danger={active && plan.overdue_count > 0} />
        {active && <Stat label="To pay off today" value={formatNaira(Number(plan.payoff_amount))} hint="No more interest" />}
        <Stat label="Rider's wallet" value={formatNaira(Number(plan.wallet_balance))} />
      </div>
      <div className="flex items-center gap-2">
        <Progress value={paidShare} className="h-2" />
        <span className="shrink-0 text-xs text-muted-foreground">{Math.round(paidShare)}% paid</span>
      </div>

      <div className="grid grid-cols-1 gap-4 lg:grid-cols-3">
        <Card className="lg:col-span-1">
          <CardHeader className="pb-2"><CardTitle className="text-base">Plan</CardTitle></CardHeader>
          <CardContent>
            <Field label="Rider" value={<Link to={`/admin/users/${plan.rider_id}`} className="text-primary hover:underline">{plan.rider_name || 'Unnamed'}</Link>} />
            <Field label="Phone" value={plan.rider_phone && <a href={`tel:${plan.rider_phone}`} className="text-primary hover:underline">{plan.rider_phone}</a>} />
            <Field label="Purpose" value={plan.purpose} />
            <Field label="Amount" value={formatNaira(Number(plan.principal))} />
            <Field label="Interest" value={<>{describeInterest(plan.interest_type, plan.interest_rate, plan.frequency)}<span className="block text-xs font-normal text-muted-foreground">{INTEREST_TYPES[plan.interest_type].label}</span></>} />
            <Field label="Repayments" value={`${plan.instalment_count} × ${FREQUENCIES[plan.frequency].label.toLowerCase()}`} />
            <Field label="First repayment" value={day(plan.first_due_date)} />
            {active && next && <Field label="Next repayment" value={`${formatNaira(Number(next.amount))} on ${day(next.due_date)}`} />}
            {Number(plan.interest_waived) > 0 && <Field label="Interest waived" value={formatNaira(Number(plan.interest_waived))} />}
            <Field label="Set up by" value={plan.created_by_name} />
            {plan.completed_at && <Field label="Paid off" value={when(plan.completed_at)} />}
            {plan.note && <Field label="Note" value={plan.note} />}
          </CardContent>
        </Card>

        <Card className="lg:col-span-2">
          <CardHeader className="pb-2">
            <CardTitle className="text-base">Repayment schedule</CardTitle>
            {active && (
              <p className="text-xs text-muted-foreground">
                Each instalment is taken from the rider's wallet when it's due, once the wallet holds all of it. Use Mark paid for a payment made outside the app.
              </p>
            )}
          </CardHeader>
          <CardContent>
            <RepaymentSchedule
              rows={plan.instalments}
              totals={{ principal: plan.principal, interest: plan.total_interest, amount: plan.total_amount }}
              action={active ? (i) => (i.status === 'pending' || i.status === 'overdue') && (
                <Button size="sm" variant="outline" className="h-7 px-2 text-xs" onClick={() => setRecording({ kind: 'instalment', instalment: i })}>
                  Mark paid
                </Button>
              ) : undefined}
            />
          </CardContent>
        </Card>
      </div>

      <RecordPaymentDialog recording={recording} plan={plan} onClose={() => setRecording(null)} onDone={() => { setRecording(null); refresh(); }} />
      <ReasonDialog
        open={cancelling}
        title="Are you sure you want to cancel this plan?"
        description={`Nothing more will be taken from ${plan.rider_name ?? 'the rider'}'s wallet for it. Instalments already paid stay paid. They'll see the reason.`}
        confirmLabel="Cancel plan"
        destructive
        onConfirm={async (reason) => {
          const { error } = await supabase.rpc('admin_cancel_hire_purchase', { p_plan_id: plan.id, p_reason: reason });
          if (error) throw error;
          toast.success('Plan cancelled');
          setCancelling(false);
          refresh();
        }}
        onClose={() => setCancelling(false)}
      />
    </AdminPage>
  );
};

export default AdminHirePurchaseDetail;
