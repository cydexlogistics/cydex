import type { ReactNode } from 'react';
import { format } from 'date-fns';
import { Badge } from '@/components/ui/badge';
import SimplePagination from '@/components/ui/simple-pagination';
import { Table, TableBody, TableCell, TableFooter, TableHead, TableHeader, TableRow } from '@/components/ui/table';
import { INSTALMENT_STATUS, PAID_VIA, type Instalment, type ScheduleRow } from '@/lib/hirePurchase';
import { usePaged } from '@/lib/pagination';
import { formatNaira } from '@/lib/pricing';
import { cn } from '@/lib/utils';

const day = (d: string) => format(new Date(`${d}T12:00:00`), 'd MMM yyyy');

interface RepaymentScheduleProps<T extends ScheduleRow> {
  rows: T[];
  /** Totals row at the bottom */
  totals?: { principal: number; interest: number; amount: number };
  /** Extra column on the right, e.g. an admin's "Mark paid" */
  action?: (row: T) => ReactNode;
  pageSize?: number;
}

const isInstalment = (r: ScheduleRow): r is Instalment => 'status' in r;

// The repayment schedule: one row per instalment, split into principal and
// interest. With saved instalments it also shows each one's status.
function RepaymentSchedule<T extends ScheduleRow>({ rows, totals, action, pageSize = 12 }: RepaymentScheduleProps<T>) {
  const paged = usePaged(rows, rows.length, pageSize);
  const withStatus = rows.some(isInstalment);

  return (
    <div className="space-y-2">
      <Table className="text-xs sm:text-sm">
        <TableHeader>
          <TableRow>
            <TableHead className="w-10">#</TableHead>
            <TableHead>Due</TableHead>
            <TableHead className="text-right">Principal</TableHead>
            <TableHead className="text-right">Interest</TableHead>
            <TableHead className="text-right">Instalment</TableHead>
            {withStatus && <TableHead>Status</TableHead>}
            {action && <TableHead className="text-right"><span className="sr-only">Action</span></TableHead>}
          </TableRow>
        </TableHeader>
        <TableBody>
          {paged.items.map((r) => {
            const inst = isInstalment(r) ? r : null;
            const waived = inst && Number(inst.interest_waived) > 0;
            return (
              <TableRow key={r.instalment_no} className={cn(inst?.status === 'overdue' && 'bg-red-50/60 dark:bg-red-500/5')}>
                <TableCell className="text-muted-foreground">{r.instalment_no}</TableCell>
                <TableCell className="whitespace-nowrap">{day(r.due_date)}</TableCell>
                <TableCell className="whitespace-nowrap text-right">{formatNaira(Number(r.principal))}</TableCell>
                <TableCell className={cn('whitespace-nowrap text-right', waived && 'text-muted-foreground line-through')}>
                  {formatNaira(Number(r.interest))}
                </TableCell>
                <TableCell className="whitespace-nowrap text-right font-medium">
                  {waived ? formatNaira(Number(inst.paid_amount)) : formatNaira(Number(r.amount))}
                </TableCell>
                {withStatus && (
                  <TableCell className="min-w-[8rem]">
                    {inst && (
                      <>
                        <Badge variant="outline" className={cn('border-transparent px-1.5 py-0 text-[11px]', INSTALMENT_STATUS[inst.status]?.className)}>
                          {INSTALMENT_STATUS[inst.status]?.label ?? inst.status}
                        </Badge>
                        {inst.status === 'paid' && (
                          <p className="mt-0.5 text-[11px] text-muted-foreground">
                            {inst.paid_via ? PAID_VIA[inst.paid_via] : 'Paid'}
                            {inst.paid_at && ` · ${format(new Date(inst.paid_at), 'd MMM yyyy')}`}
                            {waived && ' · interest waived'}
                          </p>
                        )}
                        {(inst.reference || inst.note || inst.recorded_by_name) && inst.status === 'paid' && (
                          <p className="text-[11px] text-muted-foreground">
                            {[inst.reference && `Ref ${inst.reference}`, inst.note, inst.recorded_by_name && `by ${inst.recorded_by_name}`].filter(Boolean).join(' · ')}
                          </p>
                        )}
                      </>
                    )}
                  </TableCell>
                )}
                {action && <TableCell className="text-right">{action(r)}</TableCell>}
              </TableRow>
            );
          })}
        </TableBody>
        {totals && (
          <TableFooter>
            <TableRow>
              <TableCell colSpan={2} className="font-medium">Total</TableCell>
              <TableCell className="whitespace-nowrap text-right font-medium">{formatNaira(Number(totals.principal))}</TableCell>
              <TableCell className="whitespace-nowrap text-right font-medium">{formatNaira(Number(totals.interest))}</TableCell>
              <TableCell className="whitespace-nowrap text-right font-bold">{formatNaira(Number(totals.amount))}</TableCell>
              {withStatus && <TableCell />}
              {action && <TableCell />}
            </TableRow>
          </TableFooter>
        )}
      </Table>
      {paged.pageCount > 1 && <SimplePagination page={paged.page} pageCount={paged.pageCount} onPageChange={paged.setPage} />}
    </div>
  );
}

export default RepaymentSchedule;
