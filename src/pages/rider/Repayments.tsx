import { useState } from 'react';
import { Link, Navigate } from 'react-router-dom';
import { useQueryClient } from '@tanstack/react-query';
import { format } from 'date-fns';
import { AlertTriangle, CalendarClock, ChevronDown, HandCoins, Loader2, Wallet } from 'lucide-react';
import { toast } from 'sonner';
import DashboardLayout from '@/components/layout/DashboardLayout';
import RepaymentSchedule from '@/components/hire-purchase/RepaymentSchedule';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card, CardContent, CardHeader, CardTitle } from '@/components/ui/card';
import { Collapsible, CollapsibleContent, CollapsibleTrigger } from '@/components/ui/collapsible';
import { Progress } from '@/components/ui/progress';
import { useConfirm } from '@/contexts/ConfirmContext';
import { MY_HIRE_PURCHASES_KEY, hasActivePlan, useMyHirePurchases } from '@/hooks/useMyHirePurchases';
import { supabase } from '@/integrations/supabase/client';
import { errorMessage } from '@/lib/address';
import { FREQUENCIES, PLAN_STATUS, describeInterest, nextUnpaid, settledShare, type HirePurchasePlan } from '@/lib/hirePurchase';
import { nigerianDate } from '@/lib/nigerianTime';
import { formatNaira } from '@/lib/pricing';
import { cn } from '@/lib/utils';

const day = (d: string) => format(new Date(`${d}T12:00:00`), 'd MMM yyyy');

const Figure = ({ label, value, className }: { label: string; value: string; className?: string }) => (
  <div className="rounded-md bg-muted/50 p-2">
    <p className="text-[11px] text-muted-foreground">{label}</p>
    <p className={cn('break-words text-sm font-semibold', className)}>{value}</p>
  </div>
);

const PlanCard = ({ plan, walletBalance }: { plan: HirePurchasePlan; walletBalance: number }) => {
  const confirm = useConfirm();
  const queryClient = useQueryClient();
  const [paying, setPaying] = useState<'next' | 'payoff' | null>(null);
  const [open, setOpen] = useState(plan.status === 'active');
  const active = plan.status === 'active';
  const next = nextUnpaid(plan);
  const status = PLAN_STATUS[plan.status];
  const paidShare = settledShare(plan);
  const payoff = Number(plan.payoff_amount);
  const interestSaved = Number(plan.outstanding) - payoff;

  const refresh = () => {
    queryClient.invalidateQueries({ queryKey: [MY_HIRE_PURCHASES_KEY] });
    queryClient.invalidateQueries({ queryKey: ['rider-earning-transactions'] });
  };

  const payNext = async () => {
    if (!next) return;
    if (!(await confirm({
      title: `Pay ${formatNaira(Number(next.amount))} now?`,
      description: `Instalment ${next.instalment_no} of ${plan.instalment_count}${next.due_date > nigerianDate() ? `, due ${day(next.due_date)},` : ''} will be paid from your wallet.`,
      confirmLabel: 'Yes, pay now',
    }))) return;
    setPaying('next');
    const { error } = await supabase.rpc('pay_hire_purchase_instalment', { p_plan_id: plan.id });
    setPaying(null);
    if (error) return toast.error(errorMessage(error, 'Could not make the payment'));
    toast.success('Payment made');
    refresh();
  };

  const payOff = async () => {
    if (!(await confirm({
      title: `Pay off your plan for ${formatNaira(payoff)}?`,
      description: `This pays off your “${plan.purpose}” plan from your wallet. You only pay the principal that's left, with no more interest${interestSaved > 0 ? `, so you save ${formatNaira(interestSaved)}` : ''}. Any instalment already due is paid in full.`,
      confirmLabel: 'Yes, pay it off',
    }))) return;
    setPaying('payoff');
    const { error } = await supabase.rpc('pay_off_hire_purchase', { p_plan_id: plan.id });
    setPaying(null);
    if (error) return toast.error(errorMessage(error, 'Could not pay off the plan'));
    toast.success('Plan paid off. Congratulations!');
    refresh();
  };

  return (
    <Card className={cn(active && plan.overdue_count > 0 && 'border-red-500/40')}>
      <CardHeader className="pb-2">
        <CardTitle className="flex flex-wrap items-center gap-2 text-base">
          <span className="break-words">{plan.purpose}</span>
          <Badge variant="outline" className={cn('border-transparent', status?.className)}>{status?.label ?? plan.status}</Badge>
        </CardTitle>
        <p className="text-xs text-muted-foreground">
          {formatNaira(Number(plan.principal))} · {describeInterest(plan.interest_type, plan.interest_rate, plan.frequency)}
          {' · '}{plan.instalment_count} {FREQUENCIES[plan.frequency].label.toLowerCase()} instalments from {day(plan.first_due_date)}
        </p>
      </CardHeader>
      <CardContent className="space-y-3">
        {active && plan.overdue_count > 0 && (
          <div className="flex items-start gap-2 rounded-md border border-red-500/40 bg-red-500/5 p-3 text-sm">
            <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0 text-red-600" />
            <p>
              {formatNaira(Number(plan.overdue_amount))} is overdue. It'll be taken from your wallet as soon as your wallet has enough,
              or you can pay it below.
            </p>
          </div>
        )}
        {plan.status === 'cancelled' && plan.cancel_reason && (
          <p className="rounded-md border p-3 text-sm">This plan was cancelled: {plan.cancel_reason}</p>
        )}

        <div className="grid grid-cols-2 gap-2 sm:grid-cols-4">
          <Figure label="Total to repay" value={formatNaira(Number(plan.total_amount))} />
          <Figure label="Paid" value={formatNaira(Number(plan.paid_amount))} className="text-green-700 dark:text-green-400" />
          <Figure label="Left" value={formatNaira(Number(plan.outstanding))} />
          {active && next
            ? <Figure label={next.status === 'overdue' ? 'Overdue since' : 'Next repayment'} value={`${formatNaira(Number(next.amount))} · ${day(next.due_date)}`} className={next.status === 'overdue' ? 'text-red-700 dark:text-red-400' : undefined} />
            : <Figure label="Instalments paid" value={`${plan.paid_count} of ${plan.instalment_count}`} />}
        </div>
        <div className="flex items-center gap-2">
          <Progress value={paidShare} className="h-2" />
          <span className="shrink-0 text-xs text-muted-foreground">{plan.paid_count} of {plan.instalment_count} paid</span>
        </div>
        {Number(plan.interest_waived) > 0 && (
          <p className="text-xs text-green-700 dark:text-green-400">You saved {formatNaira(Number(plan.interest_waived))} in interest by paying off early.</p>
        )}
        {plan.note && <p className="text-xs text-muted-foreground">Note: {plan.note}</p>}

        {active && next && (
          <div className="space-y-2 rounded-lg border p-3">
            <p className="flex items-center gap-1.5 text-xs text-muted-foreground">
              <CalendarClock className="h-3.5 w-3.5" /> Repayments are taken from your wallet automatically when they're due.
            </p>
            <div className="flex flex-col gap-2 sm:flex-row">
              <Button onClick={payNext} disabled={!!paying} className="sm:flex-1">
                {paying === 'next' && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
                Repay {formatNaira(Number(next.amount))} now
              </Button>
              <Button variant="outline" onClick={payOff} disabled={!!paying} className="sm:flex-1">
                {paying === 'payoff' && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
                Pay off for {formatNaira(payoff)}
              </Button>
            </div>
            <p className="text-xs text-muted-foreground">
              Paying off means you only pay the principal that's left, with no more interest
              {interestSaved > 0 ? ` (you save ${formatNaira(interestSaved)})` : ''}.
            </p>
            {walletBalance < Number(next.amount) && (
              <p className="text-xs text-amber-700 dark:text-amber-400">
                Your wallet has {formatNaira(walletBalance)}, not enough for the next instalment yet.
              </p>
            )}
          </div>
        )}

        <Collapsible open={open} onOpenChange={setOpen}>
          <CollapsibleTrigger asChild>
            <Button variant="ghost" size="sm" className="-ml-2">
              <ChevronDown className={cn('mr-1 h-4 w-4 transition-transform', open && 'rotate-180')} />
              {open ? 'Hide' : 'See'} the repayment schedule
            </Button>
          </CollapsibleTrigger>
          <CollapsibleContent className="pt-2">
            <RepaymentSchedule rows={plan.instalments} totals={{ principal: plan.principal, interest: plan.total_interest, amount: plan.total_amount }} />
          </CollapsibleContent>
        </Collapsible>
      </CardContent>
    </Card>
  );
};

// Rider: their hire purchase plans, what's paid and what's next. They can pay
// the next instalment early or pay the plan off.
const Repayments = () => {
  const { data, isLoading, error } = useMyHirePurchases();
  const plans = data?.plans ?? [];
  const walletBalance = Number(data?.wallet_balance ?? 0);

  // Only riders on an active plan have this page (it isn't in anyone else's menu)
  if (data && !hasActivePlan(plans)) return <Navigate to="/rider" replace />;

  return (
    <DashboardLayout userRole="RIDER">
      <div className="mx-auto max-w-4xl space-y-3 p-2 sm:space-y-4 sm:p-4">
        <div className="flex flex-col gap-2 sm:flex-row sm:items-end sm:justify-between">
          <div>
            <h1 className="flex items-center gap-2 text-lg font-bold sm:text-xl"><HandCoins className="h-5 w-5" /> Repayments</h1>
            <p className="text-xs text-muted-foreground sm:text-sm">Your hire purchase plans. Repayments are taken from your wallet when they're due.</p>
          </div>
          {data && (
            <Link to="/rider/earnings" className="flex items-center gap-1.5 rounded-md border px-3 py-1.5 text-sm hover:bg-muted">
              <Wallet className="h-4 w-4" /> Wallet: <span className="font-semibold">{formatNaira(walletBalance)}</span>
            </Link>
          )}
        </div>

        {isLoading ? (
          <div className="space-y-3">{[0, 1].map((i) => <div key={i} className="h-48 animate-pulse rounded-lg bg-muted" />)}</div>
        ) : error ? (
          <p className="text-sm text-destructive">{errorMessage(error, 'Could not load your repayments')}</p>
        ) : (
          plans.map((p) => <PlanCard key={p.id} plan={p} walletBalance={walletBalance} />)
        )}
      </div>
    </DashboardLayout>
  );
};

export default Repayments;
