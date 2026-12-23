// Google address lookups for the mobile apps, so the Places key stays on the
// server (a key shipped inside an app can be pulled out of it). Signed-in users only.
//   { action: 'autocomplete', input, session, lat?, lng? } -> { suggestions: [{ placeId, title, subtitle }] }
//   { action: 'details', placeId, session }                -> { place }
//   { action: 'reverse', lat, lng }                        -> { place }
// place: { place_name, formatted_address, street, city, state, country, place_id, latitude, longitude }
// Same fields as the web's address picker (src/lib/googleMaps.ts).
// Needs the GOOGLE_MAPS_SERVER_KEY secret, with Places API (New) and Geocoding API enabled.
import { createClient } from 'npm:@supabase/supabase-js@2';
import { corsHeaders, json } from '../_shared/squad.ts';

const KEY = Deno.env.get('GOOGLE_MAPS_SERVER_KEY') ?? '';

type Component = { longText?: string | null; long_name?: string; types: string[] };

function parseComponents(components: Component[] = []) {
  const find = (...types: string[]) =>
    types
      .map((t) => {
        const c = components.find((x) => x.types.includes(t));
        return c?.longText ?? c?.long_name ?? null;
      })
      .find(Boolean) ?? null;
  const street =
    [find('street_number'), find('route')].filter(Boolean).join(' ') ||
    find('premise', 'neighborhood', 'sublocality') ||
    null;
  return {
    street,
    city: find('locality', 'administrative_area_level_2', 'sublocality'),
    state: find('administrative_area_level_1'),
    country: find('country'),
  };
}

const isCoord = (v: unknown, max: number) => typeof v === 'number' && Number.isFinite(v) && Math.abs(v) <= max;
const cleanSession = (v: unknown) => (typeof v === 'string' && /^[\w-]{8,64}$/.test(v) ? v : undefined);

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  if (!KEY) return json({ error: 'Address search isn’t set up yet' }, 503);

  try {
    const userClient = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_ANON_KEY')!, {
      global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } },
      auth: { persistSession: false },
    });
    const { data: { user } } = await userClient.auth.getUser();
    if (!user) return json({ error: 'Please sign in again' }, 401);

    const body = await req.json().catch(() => ({}));

    if (body.action === 'autocomplete') {
      const input = String(body.input ?? '').trim().slice(0, 120);
      if (input.length < 3) return json({ suggestions: [] });
      const near = isCoord(body.lat, 90) && isCoord(body.lng, 180);
      const res = await fetch('https://places.googleapis.com/v1/places:autocomplete', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-Goog-Api-Key': KEY },
        body: JSON.stringify({
          input,
          includedRegionCodes: ['ng'],
          sessionToken: cleanSession(body.session),
          ...(near
            ? { locationBias: { circle: { center: { latitude: body.lat, longitude: body.lng }, radius: 30000 } } }
            : {}),
        }),
      });
      if (!res.ok) throw new Error(`autocomplete ${res.status}`);
      const data = await res.json();
      const suggestions = (data.suggestions ?? [])
        .map((s: { placePrediction?: Record<string, any> }) => s.placePrediction)
        .filter(Boolean)
        .slice(0, 6)
        .map((p: Record<string, any>) => ({
          placeId: p.placeId as string,
          title: (p.structuredFormat?.mainText?.text ?? p.text?.text ?? '') as string,
          subtitle: (p.structuredFormat?.secondaryText?.text ?? '') as string,
        }));
      return json({ suggestions });
    }

    if (body.action === 'details') {
      const placeId = String(body.placeId ?? '');
      if (!/^[\w-]{10,300}$/.test(placeId)) return json({ error: 'Unknown place' }, 400);
      const session = cleanSession(body.session);
      const url = `https://places.googleapis.com/v1/places/${placeId}${session ? `?sessionToken=${session}` : ''}`;
      const res = await fetch(url, {
        headers: {
          'X-Goog-Api-Key': KEY,
          'X-Goog-FieldMask': 'id,displayName,formattedAddress,location,addressComponents',
        },
      });
      if (!res.ok) throw new Error(`details ${res.status}`);
      const p = await res.json();
      if (!p.location) return json({ error: 'Couldn’t load that place' }, 404);
      return json({
        place: {
          place_name: p.displayName?.text ?? null,
          formatted_address: p.formattedAddress ?? p.displayName?.text ?? '',
          place_id: p.id ?? placeId,
          latitude: p.location.latitude,
          longitude: p.location.longitude,
          ...parseComponents(p.addressComponents),
        },
      });
    }

    if (body.action === 'reverse') {
      if (!isCoord(body.lat, 90) || !isCoord(body.lng, 180)) return json({ error: 'Bad location' }, 400);
      const url = `https://maps.googleapis.com/maps/api/geocode/json?latlng=${body.lat},${body.lng}&region=ng&key=${KEY}`;
      const res = await fetch(url);
      if (!res.ok) throw new Error(`geocode ${res.status}`);
      const data = await res.json();
      const r = data.results?.[0];
      return json({
        place: {
          place_name: null,
          formatted_address: r?.formatted_address ?? `${body.lat.toFixed(5)}, ${body.lng.toFixed(5)}`,
          place_id: r?.place_id ?? null,
          latitude: body.lat,
          longitude: body.lng,
          ...parseComponents(r?.address_components),
        },
      });
    }

    return json({ error: 'Unknown action' }, 400);
  } catch (error) {
    console.error('places failed:', error);
    return json({ error: 'Address lookup failed. Try again.' }, 502);
  }
});
