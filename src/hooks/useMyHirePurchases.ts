import { useQuery } from '@tanstack/react-query';
import { useAuth } from '@/contexts/SupabaseAuthContext';
import { supabase } from '@/integrations/supabase/client';
import type { HirePurchasePlan, WithdrawalHold } from '@/lib/hirePurchase';

export const MY_HIRE_PURCHASES_KEY = 'my-hire-purchases';

// A rider is "on a plan" while one is still being repaid (not paid off or cancelled)
export const hasActivePlan = (plans: HirePurchasePlan[] | undefined) => !!plans?.some((p) => p.status === 'active');

// A rider's hire purchase plans and wallet balance. `enabled` false skips the
// request (the sidebar only asks for riders).
export const useMyHirePurchases = (enabled = true) => {
  const { user } = useAuth();
  return useQuery({
    queryKey: [MY_HIRE_PURCHASES_KEY, user?.id],
    enabled: enabled && !!user?.id,
    staleTime: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('my_hire_purchases');
      if (error) throw error;
      return data as unknown as { wallet_balance: number; withdrawal_hold: WithdrawalHold; plans: HirePurchasePlan[] };
    },
  });
};
