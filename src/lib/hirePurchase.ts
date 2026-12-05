// Hire purchase plans for riders: shapes returned by the database
// (migration 20261205000000_hire_purchase.sql) and how they're described.

export type InterestType = 'flat' | 'reducing';
export type Frequency = 'daily' | 'weekly' | 'monthly';
export type PlanStatus = 'active' | 'completed' | 'cancelled';
export type InstalmentStatus = 'pending' | 'overdue' | 'paid' | 'cancelled';
export type PaidVia = 'wallet' | 'wallet_early' | 'payoff' | 'offline' | 'offline_payoff';

export interface ScheduleRow {
  instalment_no: number;
  due_date: string;
  principal: number;
  interest: number;
  amount: number;
}

export interface Instalment extends ScheduleRow {
  id: string;
  status: InstalmentStatus;
  paid_amount: number | null;
  interest_waived: number;
  paid_via: PaidVia | null;
  paid_at: string | null;
  reference: string | null;
  note: string | null;
  recorded_by_name: string | null;
  overdue_since: string | null;
}

// hp_plan_json(): a plan with its instalments and totals
export interface HirePurchasePlan {
  id: string;
  rider_id: string;
  rider_name: string | null;
  rider_email: string | null;
  rider_phone: string | null;
  purpose: string;
  principal: number;
  interest_type: InterestType;
  interest_rate: number;
  frequency: Frequency;
  instalment_count: number;
  first_due_date: string;
  total_interest: number;
  total_amount: number;
  status: PlanStatus;
  note: string | null;
  created_by_name: string | null;
  created_at: string;
  completed_at: string | null;
  cancelled_at: string | null;
  cancel_reason: string | null;
  paid_amount: number;
  paid_count: number;
  interest_waived: number;
  outstanding: number;
  overdue_count: number;
  overdue_amount: number;
  // What paying it off costs today: instalments already due in full, later ones principal only
  payoff_amount: number;
  instalments: Instalment[];
}

export interface SchedulePreview {
  principal: number;
  interest: number;
  total: number;
  instalments: ScheduleRow[];
}

export const FREQUENCIES: Record<Frequency, { label: string; period: string; every: string }> = {
  monthly: { label: 'Monthly', period: 'month', every: 'every month' },
  weekly: { label: 'Weekly', period: 'week', every: 'every week' },
  daily: { label: 'Daily', period: 'day', every: 'every day' },
};

export const INTEREST_TYPES: Record<InterestType, { label: string; hint: string }> = {
  flat: {
    label: 'Flat on the total',
    hint: 'The rate is charged once on the amount, and the total is split into equal instalments.',
  },
  reducing: {
    label: 'Reducing balance',
    hint: 'The rate is charged every period on what\'s still owed: equal instalments, with more interest at the start.',
  },
};

// "20% flat" or "5% a month, reducing"
export const describeInterest = (type: InterestType, rate: number, frequency: Frequency) =>
  type === 'flat' ? `${Number(rate)}% flat` : `${Number(rate)}% a ${FREQUENCIES[frequency].period}, reducing`;

export const PLAN_STATUS: Record<PlanStatus, { label: string; className: string }> = {
  active: { label: 'Active', className: 'bg-blue-100 text-blue-800 dark:bg-blue-500/15 dark:text-blue-300' },
  completed: { label: 'Paid off', className: 'bg-green-100 text-green-800 dark:bg-green-500/15 dark:text-green-300' },
  cancelled: { label: 'Cancelled', className: 'bg-muted text-muted-foreground' },
};

export const INSTALMENT_STATUS: Record<InstalmentStatus, { label: string; className: string }> = {
  pending: { label: 'Upcoming', className: 'bg-muted text-muted-foreground' },
  overdue: { label: 'Overdue', className: 'bg-red-100 text-red-800 dark:bg-red-500/15 dark:text-red-300' },
  paid: { label: 'Paid', className: 'bg-green-100 text-green-800 dark:bg-green-500/15 dark:text-green-300' },
  cancelled: { label: 'Cancelled', className: 'bg-muted text-muted-foreground line-through' },
};

export const PAID_VIA: Record<PaidVia, string> = {
  wallet: 'From wallet',
  wallet_early: 'Paid early from wallet',
  payoff: 'Paid off from wallet',
  offline: 'Paid outside the app',
  offline_payoff: 'Paid off outside the app',
};

// Due today or earlier and not paid: an instalment that's due now
export const isDue = (i: Pick<Instalment, 'status' | 'due_date'>, today: string) =>
  (i.status === 'pending' || i.status === 'overdue') && i.due_date <= today;

// How much of the plan is settled, 0-100. Interest waived by paying off early
// counts as settled, so a paid-off plan is always 100%.
export const settledShare = (p: { total_amount: number; paid_amount: number; interest_waived: number }) =>
  Number(p.total_amount) > 0
    ? Math.min(100, ((Number(p.paid_amount) + Number(p.interest_waived ?? 0)) / Number(p.total_amount)) * 100)
    : 0;

// What a rider's plans keep out of a withdrawal (hp_withdrawal_hold)
export interface WithdrawalHold {
  // Overdue repayments block withdrawals
  overdue_amount: number;
  // The next repayment of each active plan stays in the wallet
  reserved: number;
  next_due_date: string | null;
}

export const nextUnpaid = (plan: Pick<HirePurchasePlan, 'instalments'>) =>
  plan.instalments.find((i) => i.status === 'pending' || i.status === 'overdue') ?? null;
