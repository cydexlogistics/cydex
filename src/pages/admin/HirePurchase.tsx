import { useState } from 'react';
import { Link, useNavigate, useSearchParams } from 'react-router-dom';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { format } from 'date-fns';
import { ChevronRight, HandCoins, Plus, Search } from 'lucide-react';
import AdminPage from '@/components/admin/AdminPage';
import NewHirePurchaseDialog from '@/components/admin/hire-purchase/NewHirePurchaseDialog';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card, CardContent } from '@/components/ui/card';
import { Input } from '@/components/ui/input';
import PagedList from '@/components/ui/paged-list';
import { Progress } from '@/components/ui/progress';
import { supabase } from '@/integrations/supabase/client';
import { nairaWhole } from '@/lib/adminPeriod';
import { errorMessage } from '@/lib/address';
import { FREQUENCIES, PLAN_STATUS, describeInterest, settledShare, type Frequency, type InterestType, type PlanStatus } from '@/lib/hirePurchase';
import { cn } from '@/lib/utils';

type Filter = 'all' | 'active' | 'overdue' | 'completed' | 'cancelled';
const FILTERS: Record<Filter, string> = {
  all: 'All', active: 'Active', overdue: 'Overdue', completed: 'Paid off', cancelled: 'Cancelled',
};

interface Summary {
  active: number; overdue_plans: number; overdue_instalments: number; overdue_amount: number; outstanding: number; collected: number;
}

const Stat = ({ label, value, hint, danger }: { label: string; value: React.ReactNode; hint?: string; danger?: boolean }) => (
  <Card className={danger ? 'border-red-500/40 bg-red-500/5' : undefined}>
    <CardContent className="p-3 sm:p-4">
      <p className="text-xs text-muted-foreground">{label}</p>
      <p className={cn('mt-0.5 break-words text-lg font-bold sm:text-xl', danger && 'text-red-700 dark:text-red-400')}>{value}</p>
      {hint && <p className="text-xs text-muted-foreground">{hint}</p>}
    </CardContent>
  </Card>
);

// Admin: hire purchase plans for riders, repaid from their wallet
const AdminHirePurchase = () => {
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const [params, setParams] = useSearchParams();
  const filter = (params.get('status') as Filter) in FILTERS ? (params.get('status') as Filter) : 'all';
  const [search, setSearch] = useState('');
  const [creating, setCreating] = useState(false);

  const { data: plans = [], isLoading, error } = useQuery({
    queryKey: ['admin-hire-purchases'],
    refetchInterval: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('admin_hire_purchases');
      if (error) throw error;
      return data ?? [];
    },
  });

  const { data: summary } = useQuery({
    queryKey: ['admin-hire-purchase-summary'],
    refetchInterval: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('admin_hire_purchase_summary');
      if (error) throw error;
      return data as unknown as Summary;
    },
  });

  const q = search.trim().toLowerCase();
  const shown = plans.filter((p) => {
    if (filter === 'overdue' ? !(p.status === 'active' && Number(p.overdue_count) > 0) : filter !== 'all' && p.status !== filter) return false;
    return !q || [p.rider_name, p.rider_email, p.rider_phone, p.purpose].some((v) => v?.toLowerCase().includes(q));
  });

  return (
    <AdminPage
      title="Hire-purchase"
      icon={HandCoins}
      description="Plans for riders, repaid automatically from their wallet."
      actions={<Button onClick={() => setCreating(true)}><Plus className="mr-1.5 h-4 w-4" /> New plan</Button>}
    >
      <div className="grid grid-cols-2 gap-3 md:grid-cols-4">
        <Stat label="Active plans" value={summary?.active ?? '…'} />
        <Stat
          label="Overdue"
          value={summary ? nairaWhole(summary.overdue_amount) : '…'}
          hint={summary ? `${summary.overdue_instalments} instalment${summary.overdue_instalments === 1 ? '' : 's'} · ${summary.overdue_plans} rider${summary.overdue_plans === 1 ? '' : 's'}` : undefined}
          danger={!!summary && summary.overdue_instalments > 0}
        />
        <Stat label="Still to collect" value={summary ? nairaWhole(summary.outstanding) : '…'} hint="On schedule, with interest" />
        <Stat label="Collected" value={summary ? nairaWhole(summary.collected) : '…'} />
      </div>

      <div className="flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
        <div className="flex flex-wrap gap-1.5">
          {(Object.keys(FILTERS) as Filter[]).map((f) => (
            <Button key={f} size="sm" variant={filter === f ? 'default' : 'outline'}
              onClick={() => setParams(f === 'all' ? {} : { status: f }, { replace: true })}>
              {FILTERS[f]}
            </Button>
          ))}
        </div>
        <div className="relative sm:w-72">
          <Search className="absolute left-2.5 top-2.5 h-4 w-4 text-muted-foreground" />
          <Input value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Search rider or purpose" className="pl-8" />
        </div>
      </div>

      <Card>
        <CardContent className="p-0">
          {isLoading ? (
            <div className="space-y-2 p-4">{[0, 1, 2].map((i) => <div key={i} className="h-16 animate-pulse rounded bg-muted" />)}</div>
          ) : error ? (
            <p className="p-8 text-center text-destructive">{errorMessage(error, 'Could not load the plans')}</p>
          ) : shown.length === 0 ? (
            <p className="p-8 text-center text-muted-foreground">{plans.length === 0 ? 'No hire purchase plans yet.' : 'No plans match.'}</p>
          ) : (
            <ul className="divide-y">
              <PagedList items={shown} getKey={(p) => p.id} resetKey={`${filter}|${q}`} paginationClassName="p-3" render={(p) => {
                const status = PLAN_STATUS[p.status as PlanStatus];
                const overdue = p.status === 'active' && Number(p.overdue_count) > 0;
                const paidShare = settledShare(p);
                return (
                  <li>
                    <Link to={`/admin/hire-purchase/${p.id}`} className="flex items-center gap-3 p-3 hover:bg-muted/50 sm:px-4">
                      <div className="min-w-0 flex-1 space-y-1">
                        <p className="flex flex-wrap items-center gap-2 font-medium">
                          <span className="break-words">{p.rider_name || 'Unnamed rider'}</span>
                          <Badge variant="outline" className={cn('border-transparent', status?.className)}>{status?.label ?? p.status}</Badge>
                          {overdue && (
                            <Badge variant="outline" className="border-transparent bg-red-100 text-red-800 dark:bg-red-500/15 dark:text-red-300">
                              {Number(p.overdue_count)} overdue · {nairaWhole(p.overdue_amount)}
                            </Badge>
                          )}
                        </p>
                        <p className="break-words text-sm">{p.purpose}</p>
                        <p className="text-xs text-muted-foreground">
                          {nairaWhole(p.principal)} · {describeInterest(p.interest_type as InterestType, p.interest_rate, p.frequency as Frequency)}
                          {' · '}{p.instalment_count} {FREQUENCIES[p.frequency as Frequency]?.label.toLowerCase()} instalments
                        </p>
                        <div className="flex items-center gap-2">
                          <Progress value={paidShare} className="h-1.5 max-w-[12rem]" />
                          <span className="text-xs text-muted-foreground">
                            {nairaWhole(p.paid_amount)} of {nairaWhole(p.total_amount)} · {Number(p.paid_count)} of {p.instalment_count} paid
                            {Number(p.interest_waived) > 0 && ` · ${nairaWhole(p.interest_waived)} interest waived`}
                          </span>
                        </div>
                        {p.status === 'active' && p.next_due_date && (
                          <p className="text-xs text-muted-foreground">
                            Next: {nairaWhole(p.next_due_amount)} on {format(new Date(`${p.next_due_date}T12:00:00`), 'd MMM yyyy')}
                          </p>
                        )}
                      </div>
                      <ChevronRight className="h-4 w-4 shrink-0 text-muted-foreground" />
                    </Link>
                  </li>
                );
              }} />
            </ul>
          )}
        </CardContent>
      </Card>

      <NewHirePurchaseDialog
        open={creating}
        onClose={() => setCreating(false)}
        onCreated={(id) => {
          setCreating(false);
          queryClient.invalidateQueries({ queryKey: ['admin-hire-purchases'] });
          queryClient.invalidateQueries({ queryKey: ['admin-hire-purchase-summary'] });
          navigate(`/admin/hire-purchase/${id}`);
        }}
      />
    </AdminPage>
  );
};

export default AdminHirePurchase;
