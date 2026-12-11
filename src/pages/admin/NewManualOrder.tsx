import { useState } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import { useQueryClient } from '@tanstack/react-query';
import { format } from 'date-fns';
import { ArrowLeft, ClipboardPlus, Loader2 } from 'lucide-react';
import { toast } from 'sonner';
import AdminPage from '@/components/admin/AdminPage';
import ProfilePicker, { type PickedProfile } from '@/components/admin/orders/ProfilePicker';
import { MapLocationPicker } from '@/components/address/AddressPickerDialog';
import { Button } from '@/components/ui/button';
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '@/components/ui/card';
import { Checkbox } from '@/components/ui/checkbox';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import { Textarea } from '@/components/ui/textarea';
import { useConfirm } from '@/contexts/ConfirmContext';
import { supabase } from '@/integrations/supabase/client';
import { addressHeadline, errorMessage } from '@/lib/address';
import type { PickedLocation } from '@/lib/googleMaps';
import { nigerianDate } from '@/lib/nigerianTime';
import { isValidPhone } from '@/lib/phone';
import { formatNaira } from '@/lib/pricing';
import { cn } from '@/lib/utils';

// "" counts as 0; anything that isn't a number stays NaN so the form can flag it
const amount = (s: string) => (s.trim() === '' ? 0 : Number(s));

const Money = ({ id, label, value, onChange, hint, required }: {
  id: string; label: string; value: string; onChange: (v: string) => void; hint: string; required?: boolean;
}) => (
  <div className="space-y-1.5">
    <Label htmlFor={id}>{label}{required ? '*' : ' (optional)'}</Label>
    <Input id={id} type="number" inputMode="decimal" min={0} step="any" value={value} onChange={(e) => onChange(e.target.value)} placeholder="0" />
    <p className="text-xs text-muted-foreground">{hint}</p>
  </div>
);

const Line = ({ label, value, strong }: { label: string; value: number; strong?: boolean }) => (
  <div className={cn('flex justify-between gap-3 py-0.5 text-sm', strong && 'border-t pt-2 font-semibold')}>
    <span className={strong ? undefined : 'text-muted-foreground'}>{label}</span>
    {/* Half-typed amounts show as ₦0 rather than NaN */}
    <span>{formatNaira(Number.isFinite(value) ? Math.max(value, 0) : 0)}</span>
  </div>
);

// Admin: log an order that was taken on WhatsApp and already delivered, so it
// counts in Cydex's orders and revenue. Picked up from a registered vendor, or
// from a customer (no vendor: delivery fee and service charge only). Nothing
// goes into anyone's wallet unless ticked below.
const NewManualOrder = () => {
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const confirm = useConfirm();
  const today = nigerianDate();

  const [date, setDate] = useState(today);
  const [time, setTime] = useState('12:00');
  const [pickupFrom, setPickupFrom] = useState<'vendor' | 'customer'>('vendor');
  const [vendor, setVendor] = useState<PickedProfile | null>(null);
  const [pickupLocation, setPickupLocation] = useState<PickedLocation | null>(null);
  const [pickupName, setPickupName] = useState('');
  const [pickupPhone, setPickupPhone] = useState('');
  const [rider, setRider] = useState<PickedProfile | null>(null);
  const [phone, setPhone] = useState('');
  const [customerName, setCustomerName] = useState('');
  const [location, setLocation] = useState<PickedLocation | null>(null);
  const [directions, setDirections] = useState('');
  const [deliveryFee, setDeliveryFee] = useState('');
  const [riderCommission, setRiderCommission] = useState('');
  const [serviceCharge, setServiceCharge] = useState('');
  const [items, setItems] = useState('');
  const [vendorCommission, setVendorCommission] = useState('');
  const [creditVendor, setCreditVendor] = useState(false);
  const [creditRider, setCreditRider] = useState(false);
  const [note, setNote] = useState('');
  const [saving, setSaving] = useState(false);

  const fromCustomer = pickupFrom === 'customer';
  const fee = amount(deliveryFee);
  const riderCut = amount(riderCommission);
  const charge = amount(serviceCharge);
  // No vendor, so nothing was bought through one: those fields are hidden and count as 0
  const itemsValue = fromCustomer ? 0 : amount(items);
  const vendorCut = fromCustomer ? 0 : amount(vendorCommission);
  const riderGets = fee - riderCut;
  const vendorGets = itemsValue - vendorCut;
  const total = itemsValue + fee + charge;
  const cydex = charge + riderCut + vendorCut;

  // Nigerian time, as the admin typed it
  const when = date && time ? new Date(`${date}T${time}:00+01:00`) : null;

  const problems = [
    !when || Number.isNaN(when.getTime()) ? 'Choose the date of the order' : when > new Date() ? 'The order date can’t be in the future' : null,
    fromCustomer
      ? !pickupLocation && 'Choose where the rider picked it up'
      : !vendor && 'Choose the vendor',
    fromCustomer && pickupPhone.trim() !== '' && !isValidPhone(pickupPhone) && 'Enter a valid pickup phone number, or leave it empty',
    !rider && 'Choose the rider',
    !isValidPhone(phone) && 'Enter the customer’s phone number',
    !location && 'Choose the delivery location',
    deliveryFee.trim() === '' && 'Enter the delivery fee',
    [fee, riderCut, charge, itemsValue, vendorCut].some((n) => Number.isNaN(n) || n < 0) && 'Amounts must be 0 or more',
    riderCut > fee && 'Cydex’s commission from the rider can’t be more than the delivery fee',
    vendorCut > itemsValue && 'Cydex’s commission from the vendor can’t be more than the items value',
    total <= 0 && 'Enter what the customer paid',
  ].filter(Boolean) as string[];
  const valid = problems.length === 0;

  // Nothing to credit means the box can't be ticked
  const canCreditVendor = !fromCustomer && vendorGets > 0;
  const canCreditRider = riderGets > 0;
  const vendorTicked = creditVendor && canCreditVendor;
  const riderTicked = creditRider && canCreditRider;

  const save = async () => {
    if (!valid || !rider || !location || !when) return;
    if (fromCustomer ? !pickupLocation : !vendor) return;
    const from = fromCustomer
      ? `picked up from ${pickupName.trim() || addressHeadline(pickupLocation!)}`
      : `from ${vendor!.name}`;
    const wallets = [
      vendorTicked && `${formatNaira(vendorGets)} goes into ${vendor!.name}'s wallet`,
      riderTicked && `${formatNaira(riderGets)} goes into ${rider.name}'s wallet`,
    ].filter(Boolean);
    if (!(await confirm({
      title: 'Are you sure you want to log this order?',
      description: `${formatNaira(total)} paid on ${format(when, 'd MMM yyyy, h:mm a')}, ${from}, delivered by ${rider.name}. Cydex keeps ${formatNaira(cydex)}. ${
        wallets.length ? `${wallets.join(' and ')}, and they're notified.`
          : `Nothing goes into anyone’s wallet, and the ${fromCustomer ? 'rider' : 'vendor and rider'} won’t see it.`}`,
      confirmLabel: 'Yes, log it',
    }))) return;

    setSaving(true);
    const { data, error } = await supabase.rpc('admin_log_manual_order', {
      p_order_date: when.toISOString(),
      // No vendor for a customer pickup (the database function takes it as optional)
      p_vendor_id: fromCustomer ? null : vendor!.id,
      p_rider_id: rider.id,
      p_location: { ...location, directions: directions.trim() || null },
      p_customer_phone: phone.trim(),
      p_customer_name: customerName.trim() || undefined,
      p_delivery_fee: fee,
      p_rider_commission: riderCut,
      p_service_charge: charge,
      p_items_amount: itemsValue,
      p_vendor_commission: vendorCut,
      p_credit_vendor: vendorTicked,
      p_credit_rider: riderTicked,
      p_note: note.trim() || undefined,
      ...(fromCustomer && {
        p_pickup_location: { ...pickupLocation! },
        p_pickup_name: pickupName.trim() || undefined,
        p_pickup_phone: pickupPhone.trim() || undefined,
      }),
    });
    setSaving(false);
    if (error) return toast.error(errorMessage(error, 'Could not log the order'));
    toast.success('Order logged');
    queryClient.invalidateQueries({ queryKey: ['admin-orders'] });
    queryClient.invalidateQueries({ queryKey: ['admin-earnings'] });
    navigate(`/admin/orders/${data as string}`);
  };

  return (
    <AdminPage
      title="Add order manually"
      icon={ClipboardPlus}
      description="For an order taken on WhatsApp and already delivered, picked up from a vendor or a customer. It counts in orders and revenue, marked as a manual log."
    >
      <Button asChild variant="ghost" size="sm" className="-ml-2 w-fit">
        <Link to="/admin/orders"><ArrowLeft className="mr-1 h-4 w-4" /> All orders</Link>
      </Button>

      <div className="grid grid-cols-1 gap-4 lg:grid-cols-3">
        <div className="space-y-4 lg:col-span-2">
          <Card>
            <CardHeader className="pb-3"><CardTitle className="text-base">The order</CardTitle></CardHeader>
            <CardContent className="grid gap-4 sm:grid-cols-2">
              <div className="space-y-1.5">
                <Label htmlFor="mo-date">Date of order*</Label>
                <Input id="mo-date" type="date" max={today} value={date} onChange={(e) => setDate(e.target.value)} />
              </div>
              <div className="space-y-1.5">
                <Label htmlFor="mo-time">Time (Nigerian time)</Label>
                <Input id="mo-time" type="time" value={time} onChange={(e) => setTime(e.target.value)} />
              </div>
              <div className="space-y-1.5 sm:col-span-2">
                <Label>Picked up from*</Label>
                <div className="grid grid-cols-2 gap-2" role="radiogroup" aria-label="Picked up from">
                  {([
                    { key: 'vendor', label: 'A vendor', hint: 'A registered vendor on Cydex' },
                    { key: 'customer', label: 'A customer', hint: 'No vendor: collected from a person or place' },
                  ] as const).map((o) => (
                    <button key={o.key} type="button" role="radio" aria-checked={pickupFrom === o.key}
                      onClick={() => setPickupFrom(o.key)}
                      className={cn('rounded-md border p-3 text-left transition-colors',
                        pickupFrom === o.key ? 'border-primary bg-primary/5 ring-1 ring-primary' : 'hover:bg-muted/60')}>
                      <span className="block text-sm font-medium">{o.label}</span>
                      <span className="block text-xs text-muted-foreground">{o.hint}</span>
                    </button>
                  ))}
                </div>
              </div>
              {fromCustomer ? (
                <>
                  <div className="space-y-1.5 sm:col-span-2">
                    <Label>Pickup location*</Label>
                    <MapLocationPicker value={pickupLocation} onChange={setPickupLocation} />
                    {pickupLocation && (
                      <div className="rounded-md bg-muted p-2 text-sm">
                        <p className="font-medium">{addressHeadline(pickupLocation)}</p>
                        <p className="text-muted-foreground">{pickupLocation.formatted_address}</p>
                      </div>
                    )}
                  </div>
                  <div className="space-y-1.5">
                    <Label htmlFor="mo-pickup-name">Picked up from (name, optional)</Label>
                    <Input id="mo-pickup-name" value={pickupName} maxLength={80} onChange={(e) => setPickupName(e.target.value)} placeholder="Who handed it over" />
                  </div>
                  <div className="space-y-1.5">
                    <Label htmlFor="mo-pickup-phone">Their phone number (optional)</Label>
                    <Input id="mo-pickup-phone" type="tel" value={pickupPhone} onChange={(e) => setPickupPhone(e.target.value)} placeholder="e.g. 0803 123 4567" />
                  </div>
                </>
              ) : (
                <div className="space-y-1.5 sm:col-span-2">
                  <Label htmlFor="mo-vendor">Vendor*</Label>
                  <ProfilePicker id="mo-vendor" role="vendor" value={vendor} onChange={setVendor} />
                </div>
              )}
              <div className="space-y-1.5 sm:col-span-2">
                <Label htmlFor="mo-rider">Rider*</Label>
                <ProfilePicker id="mo-rider" role="rider" value={rider} onChange={setRider} />
              </div>
            </CardContent>
          </Card>

          <Card>
            <CardHeader className="pb-3"><CardTitle className="text-base">Customer and drop-off</CardTitle></CardHeader>
            <CardContent className="space-y-4">
              <div className="grid gap-4 sm:grid-cols-2">
                <div className="space-y-1.5">
                  <Label htmlFor="mo-phone">Customer's phone number*</Label>
                  <Input id="mo-phone" type="tel" value={phone} onChange={(e) => setPhone(e.target.value)} placeholder="e.g. 0803 123 4567" />
                </div>
                <div className="space-y-1.5">
                  <Label htmlFor="mo-name">Customer's name (optional)</Label>
                  <Input id="mo-name" value={customerName} maxLength={80} onChange={(e) => setCustomerName(e.target.value)} />
                </div>
              </div>
              <div className="space-y-1.5">
                <Label>Delivery location*</Label>
                <MapLocationPicker value={location} onChange={setLocation} />
                {location && (
                  <div className="rounded-md bg-muted p-2 text-sm">
                    <p className="font-medium">{addressHeadline(location)}</p>
                    <p className="text-muted-foreground">{location.formatted_address}</p>
                  </div>
                )}
              </div>
              <div className="space-y-1.5">
                <Label htmlFor="mo-directions">Directions (optional)</Label>
                <Input id="mo-directions" value={directions} maxLength={200} onChange={(e) => setDirections(e.target.value)} placeholder="e.g. Blue gate opposite the church" />
              </div>
            </CardContent>
          </Card>

          <Card>
            <CardHeader className="pb-3">
              <CardTitle className="text-base">What was paid</CardTitle>
              <CardDescription>Only the delivery fee is needed. Fill in the rest only where it applies.</CardDescription>
            </CardHeader>
            <CardContent className="grid gap-4 sm:grid-cols-2">
              <Money id="mo-fee" label="Delivery fee (₦)" value={deliveryFee} onChange={setDeliveryFee} required
                hint="What the customer paid for delivery. With no commission, the rider gets all of it." />
              <Money id="mo-rider-cut" label="Cydex commission from rider (₦)" value={riderCommission} onChange={setRiderCommission}
                hint="If Cydex took a cut of the delivery fee." />
              <Money id="mo-charge" label="Service charge from customer (₦)" value={serviceCharge} onChange={setServiceCharge}
                hint="If Cydex charged the customer a service charge." />
              {!fromCustomer && (
                <>
                  <div className="hidden sm:block" />
                  <Money id="mo-items" label="Items value (₦)" value={items} onChange={setItems}
                    hint="If the customer paid for the items through Cydex. Leave empty if they paid the vendor directly." />
                  <Money id="mo-vendor-cut" label="Cydex commission from vendor (₦)" value={vendorCommission} onChange={setVendorCommission}
                    hint="If Cydex took a cut of the items." />
                </>
              )}
            </CardContent>
          </Card>

          <Card>
            <CardHeader className="pb-3">
              <CardTitle className="text-base">Wallets</CardTitle>
              <CardDescription>
                {fromCustomer
                  ? "Leave this unticked if the rider was already paid outside the app. Unticked, the order counts for Cydex only and they don't see it."
                  : "Leave these unticked if the vendor and rider were already paid outside the app. Unticked, the order counts for Cydex only and they don't see it."}
              </CardDescription>
            </CardHeader>
            <CardContent className="space-y-3">
              {([
                !fromCustomer && {
                  key: 'vendor', who: vendor?.name ?? 'the vendor', checked: vendorTicked, can: canCreditVendor, amount: vendorGets, set: setCreditVendor,
                  off: 'Enter the items value to credit the vendor.',
                  on: 'Added to their wallet as a sale. They see the order in their Orders and wallet transactions, and are notified.',
                },
                {
                  key: 'rider', who: rider?.name ?? 'the rider', checked: riderTicked, can: canCreditRider, amount: riderGets, set: setCreditRider,
                  off: 'Enter the delivery fee to credit the rider.',
                  on: 'Added to their wallet as a delivery earning. They see the order in their deliveries and earnings, and are notified.',
                },
              ] as const).filter((w): w is Exclude<typeof w, false> => !!w).map((w) => (
                <label key={w.key} htmlFor={`mo-credit-${w.key}`}
                  className={cn('flex items-start gap-3 rounded-md border p-3', w.can ? 'cursor-pointer' : 'opacity-60')}>
                  <Checkbox id={`mo-credit-${w.key}`} checked={w.checked} disabled={!w.can} onCheckedChange={(c) => w.set(c === true)} className="mt-0.5" />
                  <span className="space-y-0.5">
                    <span className="block text-sm font-medium">
                      Add {w.can ? formatNaira(w.amount) : '₦0'} to {w.who}'s wallet
                    </span>
                    <span className="block text-xs text-muted-foreground">{w.can ? w.on : w.off}</span>
                  </span>
                </label>
              ))}
            </CardContent>
          </Card>

          <Card>
            <CardContent className="space-y-1.5 pt-6">
              <Label htmlFor="mo-note">Note (optional)</Label>
              <Textarea id="mo-note" value={note} maxLength={500} onChange={(e) => setNote(e.target.value)} placeholder={fromCustomer ? 'e.g. Parcel of documents. Customer paid by transfer.' : 'e.g. 2 packs of jollof rice. Customer paid by transfer.'} />
              <p className="text-xs text-muted-foreground">Shown on the order. The {fromCustomer ? 'rider sees' : 'vendor and rider see'} it if it's credited to them.</p>
            </CardContent>
          </Card>
        </div>

        <div className="space-y-4">
          <Card className="lg:sticky lg:top-4">
            <CardHeader className="pb-2"><CardTitle className="text-base">Breakdown</CardTitle></CardHeader>
            <CardContent className="space-y-3">
              <div>
                {itemsValue > 0 && <Line label="Items" value={itemsValue} />}
                <Line label="Delivery fee" value={fee} />
                {charge > 0 && <Line label="Service charge" value={charge} />}
                <Line label="Customer paid" value={total} strong />
              </div>
              <div>
                {!fromCustomer && itemsValue > 0 && <Line label="Vendor gets" value={vendorGets} />}
                <Line label="Rider gets" value={riderGets} />
                <Line label="Cydex keeps" value={cydex} strong />
              </div>
              <p className="text-xs text-muted-foreground">
                {vendorTicked || riderTicked
                  ? `Credited: ${[vendorTicked && 'vendor', riderTicked && 'rider'].filter(Boolean).join(' and ')}.`
                  : 'No wallet is credited.'}
              </p>
              {!valid && (
                <ul className="list-disc space-y-0.5 pl-4 text-xs text-muted-foreground">
                  {problems.map((p) => <li key={p}>{p}</li>)}
                </ul>
              )}
              <Button className="w-full" onClick={save} disabled={!valid || saving}>
                {saving && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
                Log order
              </Button>
            </CardContent>
          </Card>
        </div>
      </div>
    </AdminPage>
  );
};

export default NewManualOrder;
