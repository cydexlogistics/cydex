// Admins register a vendor or rider, called by a signed-in admin from
// Admin → Users → Register vendor or rider.
//   { role: 'vendor' | 'rider', email, data } -> { profile_id, status }
// data is the sign-up and onboarding details (see admin_register_validate in
// migration 20261205300000_admin_register.sql). Its files were uploaded by the
// admin into their own folder (storage only lets people upload to their own).
//
//   1. admin_register_check: everything is right and the email is free
//   2. sign-up, as if they'd signed up themselves, so Supabase sends its usual
//      "confirm your email" email. They never typed a password, so a random one
//      is set and the link opens /auth/set-password, where they choose theirs.
//   3. their files move from the admin's folder into theirs
//   4. admin_register_complete saves their onboarding, already reviewed
// If 3 or 4 fails, the account is deleted and the files go back, so the admin
// can fix the form and try again.
import { createClient } from 'npm:@supabase/supabase-js@2';
import { adminClient, corsHeaders, json } from '../_shared/squad.ts';

const DOC_FIELDS = ['license_path', 'vehicle_photo_path', 'registration_doc_path', 'id_document_path'] as const;
const PHOTO_FIELDS = ['logo_url', 'banner_url'] as const;

const randomPassword = () => {
  const bytes = crypto.getRandomValues(new Uint8Array(24));
  return btoa(String.fromCharCode(...bytes));
};

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });

  const url = Deno.env.get('SUPABASE_URL')!;
  const anonKey = Deno.env.get('SUPABASE_ANON_KEY')!;
  // Calls as the admin, so the database checks they're an admin and logs it as them
  const userClient = createClient(url, anonKey, {
    global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } },
    auth: { persistSession: false },
  });
  const db = adminClient();
  const moved: { bucket: string; from: string; to: string }[] = [];
  let newId: string | null = null;

  try {
    const { data: { user } } = await userClient.auth.getUser();
    if (!user) return json({ error: 'Please sign in again' }, 401);
    const { data: me } = await db.from('profiles').select('role').eq('id', user.id).single();
    if (String(me?.role ?? '').toLowerCase() !== 'admin') return json({ error: 'Only admins can register people' }, 403);

    const body = await req.json().catch(() => ({}));
    const role = String(body.role ?? '');
    const email = String(body.email ?? '').trim().toLowerCase();
    const data = (body.data ?? {}) as Record<string, unknown>;
    const name = String(data.name ?? '').trim();

    // 1. Check everything before creating anything
    const { error: checkError } = await userClient.rpc('admin_register_check', { p_role: role, p_email: email, p_data: data });
    if (checkError) return json({ error: checkError.message }, 400);

    // 2. Sign them up: Supabase sends its usual confirmation email
    const appUrl = (Deno.env.get('APP_URL') || req.headers.get('origin') || '').replace(/\/$/, '');
    const signUpClient = createClient(url, anonKey, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: signUp, error: signUpError } = await signUpClient.auth.signUp({
      email,
      password: randomPassword(),
      options: { data: { name, role }, emailRedirectTo: `${appUrl}/auth/set-password` },
    });
    if (signUpError || !signUp.user) return json({ error: signUpError?.message || 'Could not create the account' }, 400);
    // Supabase hides an email that's already registered behind a user with no identities
    if (!signUp.user.identities?.length) return json({ error: 'This email already has a Cydex account' }, 409);
    newId = signUp.user.id;

    // 3. Their files, from the admin's folder into theirs
    const mine = `${user.id}/`;
    const moveInto = async (bucket: string, from: string) => {
      if (!from.startsWith(mine)) throw new Error('Upload the files again');
      const to = `${newId}/${from.slice(mine.length)}`;
      const { error } = await db.storage.from(bucket).move(from, to);
      if (error) throw new Error(`Could not move an uploaded file: ${error.message}`);
      moved.push({ bucket, from, to });
      return to;
    };
    const saved: Record<string, unknown> = { ...data };
    for (const field of DOC_FIELDS) {
      const path = typeof data[field] === 'string' ? (data[field] as string) : '';
      if (path) saved[field] = await moveInto('verification-docs', path);
    }
    for (const field of PHOTO_FIELDS) {
      const photoUrl = typeof data[field] === 'string' ? (data[field] as string) : '';
      if (!photoUrl) continue;
      const path = decodeURIComponent(photoUrl.split('/store-images/')[1] ?? '');
      saved[field] = db.storage.from('store-images').getPublicUrl(await moveInto('store-images', path)).data.publicUrl;
    }

    // 4. Their onboarding, already reviewed
    const { data: status, error: completeError } = await userClient.rpc('admin_register_complete', { p_profile_id: newId, p_data: saved });
    if (completeError) throw new Error(completeError.message);

    return json({ profile_id: newId, status });
  } catch (e) {
    console.error('admin-register', e);
    // Undo: files back to the admin's folder, account deleted
    for (const m of moved.reverse()) {
      await db.storage.from(m.bucket).move(m.to, m.from).catch(() => undefined);
    }
    if (newId) await db.auth.admin.deleteUser(newId).catch(() => undefined);
    return json({ error: e instanceof Error ? e.message : 'Could not register them' }, 500);
  }
});
