import { useEffect, useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import { supabase } from '@/integrations/supabase/client';

export interface PickedProfile {
  id: string;
  name: string;
  email: string | null;
  phone: string | null;
}

interface Props {
  id: string;
  role: 'vendor' | 'rider';
  value: PickedProfile | null;
  onChange: (p: PickedProfile | null) => void;
}

// Admin: search registered vendors or riders by name, email or phone and pick one
const ProfilePicker = ({ id, role, value, onChange }: Props) => {
  const [search, setSearch] = useState('');
  const [query, setQuery] = useState('');

  useEffect(() => {
    const t = setTimeout(() => setQuery(search.trim()), 300);
    return () => clearTimeout(t);
  }, [search]);

  const { data: people = [], isLoading } = useQuery({
    queryKey: ['admin-pick-profile', role, query],
    enabled: !value,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('admin_users', { p_search: query || undefined, p_role: role, p_limit: 8, p_offset: 0 });
      if (error) throw error;
      return data ?? [];
    },
  });

  if (value) {
    return (
      <div className="flex items-center justify-between gap-2 rounded-md border px-3 py-2 text-sm">
        <span className="min-w-0 truncate">
          <span className="font-medium">{value.name}</span>{' '}
          <span className="text-xs text-muted-foreground">{[value.phone, value.email].filter(Boolean).join(' · ')}</span>
        </span>
        <Button type="button" variant="ghost" size="sm" onClick={() => onChange(null)}>Change</Button>
      </div>
    );
  }

  return (
    <div className="space-y-1.5">
      <Input id={id} value={search} onChange={(e) => setSearch(e.target.value)} placeholder={`Search ${role}s by name, email or phone`} />
      <ul className="max-h-44 divide-y overflow-y-auto rounded-md border">
        {isLoading ? <li className="p-2 text-sm text-muted-foreground">Searching…</li>
          : people.length === 0 ? <li className="p-2 text-sm text-muted-foreground">No {role}s found.</li>
            : people.map((p) => (
              <li key={p.id}>
                <button
                  type="button"
                  className="w-full px-3 py-2 text-left text-sm hover:bg-muted"
                  onClick={() => onChange({ id: p.id, name: p.name ?? (role === 'vendor' ? 'Vendor' : 'Rider'), email: p.email, phone: p.phone })}
                >
                  {p.name ?? 'Unnamed'}{' '}
                  <span className="text-xs text-muted-foreground">
                    {[p.phone, p.email].filter(Boolean).join(' · ')}
                    {p.verification_status && p.verification_status !== 'verified' ? ` · ${p.verification_status}` : ''}
                  </span>
                </button>
              </li>
            ))}
      </ul>
    </div>
  );
};

export default ProfilePicker;
