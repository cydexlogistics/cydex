import { useEffect, useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import { addDays, addMonths, addWeeks, format } from 'date-fns';
import { Loader2 } from 'lucide-react';
import { toast } from 'sonner';
import RepaymentSchedule from '@/components/hire-purchase/RepaymentSchedule';
import { Button } from '@/components/ui/button';
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select';
import { Textarea } from '@/components/ui/textarea';
import { useConfirm } from '@/contexts/ConfirmContext';
import { supabase } from '@/integrations/supabase/client';
import { errorMessage } from '@/lib/address';
import { FREQUENCIES, INTEREST_TYPES, describeInterest, type Frequency, type InterestType, type SchedulePreview } from '@/lib/hirePurchase';
import { nigerianDate } from '@/lib/nigerianTime';
import { formatNaira } from '@/lib/pricing';

// One period after today (Nigerian time), as "YYYY-MM-DD"
const onePeriodFromToday = (frequency: Frequency) => {
  const today = new Date(`${nigerianDate()}T12:00:00`);
  const next = frequency === 'daily' ? addDays(today, 1) : frequency === 'weekly' ? addWeeks(today, 1) : addMonths(today, 1);
  return format(next, 'yyyy-MM-dd');
};

type Draft = {
  rider: { id: string; name: string; email: string | null } | null;
  purpose: string; amount: string; interest_type: InterestType; rate: string; frequency: Frequency;
  count: string; first_due: string; note: string;
};

const blank = (): Draft => ({
  rider: null, purpose: '', amount: '', interest_type: 'flat', rate: '', frequency: 'monthly', count: '', first_due: onePeriodFromToday('monthly'), note: '',
});

// Waits until typing stops before asking the database for the breakdown
function useDebounced<T>(value: T, ms = 400) {
  const [v, setV] = useState(value);
  useEffect(() => {
    const t = setTimeout(() => setV(value), ms);
    return () => clearTimeout(t);
  }, [value, ms]);
  return v;
}

interface Props {
  open: boolean;
  onClose: () => void;
  onCreated: (id: string) => void;
}

// Admin: set up a hire purchase plan for a rider. The breakdown is worked out
// by the database (the same calculation that saves it) and shown before saving.
const NewHirePurchaseDialog = ({ open, onClose, onCreated }: Props) => {
  const confirm = useConfirm();
  const [draft, setDraft] = useState<Draft>(blank);
  const [saving, setSaving] = useState(false);
  const [riderSearch, setRiderSearch] = useState('');
  const riderQuery = useDebounced(riderSearch.trim(), 300);

  useEffect(() => {
    if (open) { setDraft(blank()); setRiderSearch(''); }
  }, [open]);

  const { data: riders = [] } = useQuery({
    queryKey: ['admin-hp-riders', riderQuery],
    enabled: open && !draft.rider,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('admin_users', { p_search: riderQuery || undefined, p_role: 'rider', p_limit: 8, p_offset: 0 });
      if (error) throw error;
      return data ?? [];
    },
  });

  const amount = Number(draft.amount);
  const rate = draft.rate.trim() === '' ? NaN : Number(draft.rate);
  const count = Number(draft.count);
  const terms = {
    amount, rate, count, interest_type: draft.interest_type, frequency: draft.frequency, first_due: draft.first_due,
  };
  const termsValid = amount > 0 && amount <= 100_000_000 && rate >= 0 && rate <= 100
    && Number.isInteger(count) && count >= 1 && count <= 1000 && !!draft.first_due && draft.first_due >= nigerianDate();
  const debounced = useDebounced(terms);
  const debouncedValid = useDebounced(termsValid);

  const preview = useQuery({
    queryKey: ['admin-hp-preview', debounced],
    enabled: open && debouncedValid,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('admin_hire_purchase_preview', {
        p_principal: debounced.amount, p_rate: debounced.rate, p_interest_type: debounced.interest_type,
        p_frequency: debounced.frequency, p_count: debounced.count, p_first_due: debounced.first_due,
      });
      if (error) throw error;
      return data as unknown as SchedulePreview;
    },
  });
  // Only show a breakdown that matches what's typed now
  const upToDate = termsValid && JSON.stringify(debounced) === JSON.stringify(terms);
  const schedule = upToDate ? preview.data : undefined;
  const valid = !!draft.rider && draft.purpose.trim().length >= 2 && termsValid && !!schedule;

  const setFrequency = (frequency: Frequency) => setDraft((d) => ({
    ...d, frequency,
    // Keep a date the admin chose; move the default along with the frequency
    first_due: d.first_due === onePeriodFromToday(d.frequency) ? onePeriodFromToday(frequency) : d.first_due,
  }));

  const save = async () => {
    if (!valid || !draft.rider || !schedule) return;
    const first = schedule.instalments[0];
    if (!(await confirm({
      title: `Are you sure you want to set up this plan for ${draft.rider.name}?`,
      description: `${draft.purpose.trim()}: ${formatNaira(amount)} at ${describeInterest(draft.interest_type, rate, draft.frequency)}, so ${formatNaira(Number(schedule.total))} to repay in ${count} ${FREQUENCIES[draft.frequency].label.toLowerCase()} instalments, the first (${formatNaira(Number(first.amount))}) on ${format(new Date(`${first.due_date}T12:00:00`), 'd MMM yyyy')}. Each one is taken from their wallet automatically when it's due. They'll be notified now.`,
      confirmLabel: 'Yes, set it up',
    }))) return;
    setSaving(true);
    const { data, error } = await supabase.rpc('admin_create_hire_purchase', {
      p_rider_id: draft.rider.id, p_purpose: draft.purpose.trim(), p_principal: amount, p_rate: rate,
      p_interest_type: draft.interest_type, p_frequency: draft.frequency, p_count: count, p_first_due: draft.first_due,
      p_note: draft.note.trim() || undefined,
    });
    setSaving(false);
    if (error) return toast.error(errorMessage(error, 'Could not set up the plan'));
    toast.success('Hire purchase plan set up');
    onCreated(data as string);
  };

  const period = FREQUENCIES[draft.frequency].period;

  return (
    <Dialog open={open} onOpenChange={(o) => !o && !saving && onClose()}>
      <DialogContent className="max-h-[92vh] max-w-3xl overflow-y-auto">
        <DialogHeader>
          <DialogTitle>New hire purchase plan</DialogTitle>
          <DialogDescription>Repayments are taken from the rider's wallet when they're due. Check the breakdown before saving.</DialogDescription>
        </DialogHeader>

        <div className="grid gap-4 md:grid-cols-2">
          <div className="space-y-1.5 md:col-span-2">
            <Label htmlFor="hp-rider">Rider</Label>
            {draft.rider ? (
              <div className="flex items-center justify-between gap-2 rounded-md border px-3 py-2 text-sm">
                <span className="min-w-0 truncate">
                  <span className="font-medium">{draft.rider.name}</span>{' '}
                  <span className="text-xs text-muted-foreground">{draft.rider.email}</span>
                </span>
                <Button variant="ghost" size="sm" onClick={() => setDraft({ ...draft, rider: null })}>Change</Button>
              </div>
            ) : (
              <>
                <Input id="hp-rider" value={riderSearch} onChange={(e) => setRiderSearch(e.target.value)} placeholder="Search riders by name, email or phone" />
                <ul className="max-h-40 divide-y overflow-y-auto rounded-md border">
                  {riders.length === 0 ? <li className="p-2 text-sm text-muted-foreground">No riders found.</li>
                    : riders.map((r) => (
                      <li key={r.id}>
                        <button type="button" className="w-full px-3 py-2 text-left text-sm hover:bg-muted"
                          onClick={() => setDraft({ ...draft, rider: { id: r.id, name: r.name ?? 'Rider', email: r.email } })}>
                          {r.name ?? 'Unnamed'} <span className="text-xs text-muted-foreground">{r.email}{r.phone ? ` · ${r.phone}` : ''}</span>
                        </button>
                      </li>
                    ))}
                </ul>
              </>
            )}
          </div>

          <div className="space-y-1.5 md:col-span-2">
            <Label htmlFor="hp-purpose">Purpose</Label>
            <Input id="hp-purpose" value={draft.purpose} maxLength={120} onChange={(e) => setDraft({ ...draft, purpose: e.target.value })} placeholder="e.g. Electric bike" />
            <p className="text-xs text-muted-foreground">What the plan is for. The rider sees this.</p>
          </div>

          <div className="space-y-1.5">
            <Label htmlFor="hp-amount">Amount (₦)</Label>
            <Input id="hp-amount" type="number" inputMode="decimal" min={0} step="any" value={draft.amount} onChange={(e) => setDraft({ ...draft, amount: e.target.value })} placeholder="e.g. 500000" />
          </div>

          <div className="space-y-1.5">
            <Label>Repayment frequency</Label>
            <Select value={draft.frequency} onValueChange={(v) => setFrequency(v as Frequency)}>
              <SelectTrigger><SelectValue /></SelectTrigger>
              <SelectContent>
                {(Object.keys(FREQUENCIES) as Frequency[]).map((f) => <SelectItem key={f} value={f}>{FREQUENCIES[f].label}</SelectItem>)}
              </SelectContent>
            </Select>
          </div>

          <div className="space-y-1.5">
            <Label>Interest</Label>
            <Select value={draft.interest_type} onValueChange={(v) => setDraft({ ...draft, interest_type: v as InterestType })}>
              <SelectTrigger><SelectValue /></SelectTrigger>
              <SelectContent>
                {(Object.keys(INTEREST_TYPES) as InterestType[]).map((t) => <SelectItem key={t} value={t}>{INTEREST_TYPES[t].label}</SelectItem>)}
              </SelectContent>
            </Select>
            <p className="text-xs text-muted-foreground">{INTEREST_TYPES[draft.interest_type].hint}</p>
          </div>

          <div className="space-y-1.5">
            <Label htmlFor="hp-rate">{draft.interest_type === 'flat' ? 'Interest rate (%)' : `Interest rate (% per ${period})`}</Label>
            <Input id="hp-rate" type="number" inputMode="decimal" min={0} max={100} step="any" value={draft.rate} onChange={(e) => setDraft({ ...draft, rate: e.target.value })} placeholder={draft.interest_type === 'flat' ? 'e.g. 20' : 'e.g. 5'} />
            {draft.rate.trim() !== '' && !(rate >= 0 && rate <= 100) && <p className="text-xs text-destructive">Between 0 and 100.</p>}
          </div>

          <div className="space-y-1.5">
            <Label htmlFor="hp-count">Number of instalments</Label>
            <Input id="hp-count" type="number" inputMode="numeric" min={1} max={1000} step={1} value={draft.count} onChange={(e) => setDraft({ ...draft, count: e.target.value })} placeholder={draft.frequency === 'monthly' ? 'e.g. 12' : draft.frequency === 'weekly' ? 'e.g. 52' : 'e.g. 90'} />
            {draft.count.trim() !== '' && !(Number.isInteger(count) && count >= 1 && count <= 1000) && <p className="text-xs text-destructive">A whole number from 1 to 1,000.</p>}
          </div>

          <div className="space-y-1.5">
            <Label htmlFor="hp-first">First repayment</Label>
            <Input id="hp-first" type="date" min={nigerianDate()} value={draft.first_due} onChange={(e) => setDraft({ ...draft, first_due: e.target.value })} />
            <p className="text-xs text-muted-foreground">Then {FREQUENCIES[draft.frequency].every} after that.</p>
          </div>

          <div className="space-y-1.5 md:col-span-2">
            <Label htmlFor="hp-note">Note (optional)</Label>
            <Textarea id="hp-note" rows={2} value={draft.note} onChange={(e) => setDraft({ ...draft, note: e.target.value })} placeholder="e.g. Bike registration ABC-123-XY. The rider sees this too." />
          </div>
        </div>

        {/* Breakdown */}
        <div className="space-y-3 rounded-lg border p-3">
          <p className="text-sm font-semibold">Breakdown</p>
          {!termsValid ? (
            <p className="text-sm text-muted-foreground">Enter the amount, interest rate, number of instalments and first repayment date to see the breakdown.</p>
          ) : preview.error && upToDate ? (
            <p className="text-sm text-destructive">{errorMessage(preview.error, 'Could not work out the breakdown')}</p>
          ) : !schedule ? (
            <div className="space-y-2">{[0, 1, 2].map((i) => <div key={i} className="h-6 animate-pulse rounded bg-muted" />)}</div>
          ) : (
            <>
              <div className="grid grid-cols-2 gap-2 sm:grid-cols-4">
                {[
                  ['Amount', formatNaira(Number(schedule.principal))],
                  ['Interest', formatNaira(Number(schedule.interest))],
                  ['Total to repay', formatNaira(Number(schedule.total))],
                  [`Each ${period}`, schedule.instalments.length > 1 && Number(schedule.instalments[0].amount) !== Number(schedule.instalments[schedule.instalments.length - 1].amount)
                    ? `${formatNaira(Number(schedule.instalments[0].amount))} (last ${formatNaira(Number(schedule.instalments[schedule.instalments.length - 1].amount))})`
                    : formatNaira(Number(schedule.instalments[0].amount))],
                ].map(([label, value]) => (
                  <div key={label} className="rounded-md bg-muted/50 p-2">
                    <p className="text-xs text-muted-foreground">{label}</p>
                    <p className="break-words text-sm font-semibold">{value}</p>
                  </div>
                ))}
              </div>
              <RepaymentSchedule rows={schedule.instalments} totals={{ principal: schedule.principal, interest: schedule.interest, amount: schedule.total }} />
            </>
          )}
        </div>

        <DialogFooter>
          <Button variant="outline" onClick={onClose} disabled={saving}>Cancel</Button>
          <Button onClick={save} disabled={!valid || saving}>
            {saving && <Loader2 className="mr-2 h-4 w-4 animate-spin" />} Save plan
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
};

export default NewHirePurchaseDialog;
