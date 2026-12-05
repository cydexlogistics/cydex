import { useRef, useState } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { ArrowLeft, Bike, ImagePlus, Loader2, MapPin, Store, UserPlus, X } from 'lucide-react';
import { toast } from 'sonner';
import AdminPage from '@/components/admin/AdminPage';
import { AddressPickerDialog } from '@/components/address/AddressPickerDialog';
import DocumentUpload from '@/components/onboarding/DocumentUpload';
import OpeningHoursEditor from '@/components/vendor/hours/OpeningHoursEditor';
import { Button } from '@/components/ui/button';
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '@/components/ui/card';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import { RadioGroup, RadioGroupItem } from '@/components/ui/radio-group';
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select';
import { useConfirm } from '@/contexts/ConfirmContext';
import { useAuth } from '@/contexts/SupabaseAuthContext';
import type { AddressInput } from '@/hooks/useAddresses';
import { useVehicleTypes } from '@/hooks/useVehicleTypes';
import { supabase } from '@/integrations/supabase/client';
import { addressHeadline, errorMessage } from '@/lib/address';
import { invokeFunction } from '@/lib/edgeFunctions';
import { DEFAULT_HOURS, hoursProblem, type OpeningHours } from '@/lib/openingHours';
import { isValidEmail, isValidPhone } from '@/lib/phone';
import { checkUploadSize, uploadPhoto, type PhotoKind } from '@/lib/uploads';
import { ID_TYPES } from '@/lib/verification';
import { cn } from '@/lib/utils';

type Role = 'vendor' | 'rider';

// A store logo or banner. Uploaded into the admin's own folder; admin-register
// moves it into the new account's folder.
const PhotoField = ({
  label, kind, value, onChange, required,
}: { label: string; kind: PhotoKind; value: string | null; onChange: (url: string | null) => void; required?: boolean }) => {
  const { user } = useAuth();
  const input = useRef<HTMLInputElement>(null);
  const [uploading, setUploading] = useState(false);

  const upload = async (file?: File) => {
    if (!file || !user?.id || !checkUploadSize(file)) return;
    setUploading(true);
    try {
      onChange(await uploadPhoto(file, user.id, kind));
    } catch (e) {
      toast.error(errorMessage(e, 'Upload failed'));
    } finally {
      setUploading(false);
      if (input.current) input.current.value = '';
    }
  };

  return (
    <div className="space-y-1.5">
      <Label>{label}{required ? '*' : ' (optional)'}</Label>
      <div className="flex items-center gap-3">
        <div className={cn('flex shrink-0 items-center justify-center overflow-hidden rounded-lg border bg-muted', kind === 'logo' ? 'h-16 w-16' : 'h-16 w-32')}>
          {value ? <img src={value} alt={label} className="h-full w-full object-cover" /> : <ImagePlus className="h-5 w-5 text-muted-foreground" />}
        </div>
        <Button type="button" variant="outline" size="sm" disabled={uploading} onClick={() => input.current?.click()}>
          {uploading && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
          {value ? 'Replace' : 'Upload'}
        </Button>
        {value && !required && (
          <Button type="button" variant="ghost" size="sm" onClick={() => onChange(null)}><X className="mr-1 h-4 w-4" /> Remove</Button>
        )}
      </div>
      <input ref={input} type="file" accept="image/png,image/jpeg,image/webp" className="hidden" onChange={(e) => upload(e.target.files?.[0])} />
    </div>
  );
};

// Admin: register a vendor or rider with their sign-up and onboarding details.
// They get Supabase's usual "confirm your email" email, choose a password from
// its link, and land on their dashboard already verified (vendors without a
// licence: live as unverified, as when they sign up themselves).
const RegisterUser = () => {
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const confirm = useConfirm();
  const [role, setRole] = useState<Role>('rider');
  const [saving, setSaving] = useState(false);

  // Both
  const [name, setName] = useState('');
  const [email, setEmail] = useState('');
  const [phone, setPhone] = useState('');
  const [address, setAddress] = useState<AddressInput | null>(null);
  const [pickingAddress, setPickingAddress] = useState(false);

  // Vendor
  const [categoryId, setCategoryId] = useState('');
  const [logo, setLogo] = useState<string | null>(null);
  const [banner, setBanner] = useState<string | null>(null);
  const [prepMinutes, setPrepMinutes] = useState('15');
  const [hours, setHours] = useState<OpeningHours>(DEFAULT_HOURS);
  const [registered, setRegistered] = useState<'yes' | 'no' | ''>('');
  const [licensePath, setLicensePath] = useState<string | null>(null);

  // Rider
  const { types: vehicleTypes, byKey } = useVehicleTypes(true);
  const [vehicleType, setVehicleType] = useState('');
  const [color, setColor] = useState('');
  const [vehiclePhoto, setVehiclePhoto] = useState<string | null>(null);
  const [registration, setRegistration] = useState('');
  const [registrationDoc, setRegistrationDoc] = useState<string | null>(null);
  const [idType, setIdType] = useState('');
  const [idPath, setIdPath] = useState<string | null>(null);

  const { data: categories = [] } = useQuery({
    queryKey: ['business-categories'],
    queryFn: async () => {
      const { data, error } = await supabase.from('business_categories').select('id, name').eq('is_active', true).order('name');
      if (error) throw error;
      return data ?? [];
    },
  });

  const type = byKey(vehicleType);
  const needsDetails = !!type?.needs_details;
  const needsRegistration = !!type?.needs_registration;
  const hoursError = hoursProblem(hours);
  const prepOk = prepMinutes !== '' && Number(prepMinutes) >= 0 && Number(prepMinutes) <= 240;
  const isVendor = role === 'vendor';

  const common = name.trim().length >= 2 && isValidEmail(email.trim()) && isValidPhone(phone) && !!address;
  const vendorReady = !!categoryId && !!logo && prepOk && !hoursError && !!registered && (registered === 'no' || !!licensePath);
  const riderReady = !!type && (!needsDetails || (!!color.trim() && !!vehiclePhoto))
    && (!needsRegistration || (!!registration.trim() && !!registrationDoc)) && !!idType && !!idPath;
  const ready = common && (isVendor ? vendorReady : riderReady);

  const submit = async () => {
    if (!ready || !address) return;
    const outcome = isVendor
      ? registered === 'yes' ? 'Their store goes live as verified.' : 'Their store goes live as unverified (no licence), like a vendor who signs up without one.'
      : 'They\'re verified and can take deliveries once they\'ve set their password.';
    if (!(await confirm({
      title: `Register ${name.trim()} as a ${role}?`,
      description: `We'll email ${email.trim()} the usual “confirm your email” link. It lets them choose a password and sign in. ${outcome} Nothing goes to Verifications.`,
      confirmLabel: 'Yes, register',
    }))) return;

    setSaving(true);
    try {
      const data = {
        name: name.trim(),
        phone: phone.trim(),
        address,
        ...(isVendor
          ? {
            category_id: categoryId, logo_url: logo, banner_url: banner, prep_time_minutes: Number(prepMinutes), opening_hours: hours,
            is_registered: registered === 'yes', license_path: registered === 'yes' ? licensePath : null,
          }
          : {
            vehicle_type: vehicleType,
            vehicle_color: needsDetails ? color.trim() : null,
            vehicle_photo_path: needsDetails ? vehiclePhoto : null,
            vehicle_registration: needsRegistration ? registration.trim() : null,
            registration_doc_path: needsRegistration ? registrationDoc : null,
            id_document_type: idType,
            id_document_path: idPath,
          }),
      };
      const res = await invokeFunction<{ profile_id: string; status: string }>('admin-register', { role, email: email.trim(), data });
      queryClient.invalidateQueries({ queryKey: ['admin-users'] });
      toast.success(`${name.trim()} is registered. We've emailed them to confirm their email.`);
      navigate(`/admin/users/${res.profile_id}`);
    } catch (e) {
      toast.error(errorMessage(e, 'Could not register them'));
    } finally {
      setSaving(false);
    }
  };

  return (
    <AdminPage title="Register a vendor or rider" icon={UserPlus} description="Their sign-up and onboarding details in one go. No review needed afterwards.">
      <Button asChild variant="ghost" size="sm" className="-ml-2 w-fit">
        <Link to="/admin/users"><ArrowLeft className="mr-1 h-4 w-4" /> All users</Link>
      </Button>

      <div className="mx-auto max-w-2xl space-y-4">
        <div className="grid grid-cols-2 gap-2">
          {([['rider', 'Rider', Bike], ['vendor', 'Vendor', Store]] as const).map(([value, label, Icon]) => (
            <button key={value} type="button" onClick={() => setRole(value)}
              className={cn('flex items-center justify-center gap-2 rounded-lg border p-3 text-sm font-medium',
                role === value ? 'border-primary bg-primary/10 text-primary' : 'hover:bg-muted')}>
              <Icon className="h-4 w-4" /> {label}
            </button>
          ))}
        </div>

        <Card>
          <CardHeader className="pb-3">
            <CardTitle className="text-base">Sign-up details</CardTitle>
            <CardDescription>They'll be emailed at this address to confirm it and choose a password.</CardDescription>
          </CardHeader>
          <CardContent className="space-y-4">
            <div className="space-y-1.5">
              <Label htmlFor="rg-name">{isVendor ? 'Store name*' : 'Full name*'}</Label>
              <Input id="rg-name" value={name} onChange={(e) => setName(e.target.value)} placeholder={isVendor ? "e.g. Mama's Kitchen" : 'e.g. Bola Ade'} />
              {isVendor && <p className="text-xs text-muted-foreground">Customers see this name.</p>}
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="rg-email">Email*</Label>
              <Input id="rg-email" type="email" value={email} onChange={(e) => setEmail(e.target.value)} placeholder="name@example.com" />
              {email && !isValidEmail(email.trim()) && <p className="text-xs text-destructive">Enter a valid email address.</p>}
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="rg-phone">Phone number*</Label>
              <Input id="rg-phone" type="tel" value={phone} onChange={(e) => setPhone(e.target.value)} placeholder="e.g. 08012345678" />
              {phone && !isValidPhone(phone) && <p className="text-xs text-destructive">Enter a full phone number.</p>}
            </div>
            <div className="space-y-1.5">
              <Label>{isVendor ? 'Store address*' : 'Home address*'}</Label>
              <div className="flex flex-col gap-2 rounded-md border p-3 sm:flex-row sm:items-center">
                <MapPin className="hidden h-4 w-4 shrink-0 text-muted-foreground sm:block" />
                <div className="min-w-0 flex-1 text-sm">
                  {address ? (
                    <>
                      <p className="font-medium">{addressHeadline(address)}</p>
                      <p className="text-muted-foreground">{address.formatted_address}</p>
                      {address.directions && <p className="mt-1 text-xs text-muted-foreground">Directions: {address.directions}</p>}
                    </>
                  ) : <p className="text-muted-foreground">No address yet</p>}
                </div>
                <Button type="button" variant="outline" size="sm" onClick={() => setPickingAddress(true)}>{address ? 'Change' : 'Add address'}</Button>
              </div>
            </div>
          </CardContent>
        </Card>

        {isVendor ? (
          <>
            <Card>
              <CardHeader className="pb-3"><CardTitle className="text-base">Store</CardTitle></CardHeader>
              <CardContent className="space-y-4">
                <div className="space-y-1.5">
                  <Label>Business category*</Label>
                  <Select value={categoryId} onValueChange={setCategoryId}>
                    <SelectTrigger><SelectValue placeholder="Choose a category" /></SelectTrigger>
                    <SelectContent>{categories.map((c) => <SelectItem key={c.id} value={c.id}>{c.name}</SelectItem>)}</SelectContent>
                  </Select>
                </div>
                <PhotoField label="Logo" kind="logo" value={logo} onChange={setLogo} required />
                <PhotoField label="Banner" kind="banner" value={banner} onChange={setBanner} />
              </CardContent>
            </Card>
            <Card>
              <CardHeader className="pb-3"><CardTitle className="text-base">Opening hours and preparation time</CardTitle></CardHeader>
              <CardContent>
                <OpeningHoursEditor prepMinutes={prepMinutes} onPrepChange={setPrepMinutes} hours={hours} onHoursChange={setHours} />
                {hoursError && <p className="mt-2 text-xs text-destructive">{hoursError}</p>}
              </CardContent>
            </Card>
            <Card>
              <CardHeader className="pb-3">
                <CardTitle className="text-base">Registration</CardTitle>
                <CardDescription>With a business licence the store is verified (with the badge). Without one it's live as unverified.</CardDescription>
              </CardHeader>
              <CardContent className="space-y-4">
                <div className="space-y-2">
                  <Label>Is this a registered business?*</Label>
                  <RadioGroup value={registered} onValueChange={(v) => setRegistered(v as 'yes' | 'no')} className="flex gap-6">
                    <label className="flex items-center gap-2 text-sm"><RadioGroupItem value="yes" /> Yes</label>
                    <label className="flex items-center gap-2 text-sm"><RadioGroupItem value="no" /> No</label>
                  </RadioGroup>
                </div>
                {registered === 'yes' && <DocumentUpload kind="license" value={licensePath} onChange={setLicensePath} label="Business licence (CAC certificate)*" />}
              </CardContent>
            </Card>
          </>
        ) : (
          <>
            <Card>
              <CardHeader className="pb-3"><CardTitle className="text-base">Vehicle</CardTitle></CardHeader>
              <CardContent className="space-y-4">
                <div className="space-y-1.5">
                  <Label>Type*</Label>
                  <Select value={vehicleType} onValueChange={setVehicleType}>
                    <SelectTrigger><SelectValue placeholder="Choose" /></SelectTrigger>
                    <SelectContent>{vehicleTypes.filter((t) => t.is_active).map((v) => <SelectItem key={v.key} value={v.key}>{v.name}</SelectItem>)}</SelectContent>
                  </Select>
                </div>
                {needsDetails && (
                  <>
                    <div className="space-y-1.5">
                      <Label htmlFor="rg-color">Colour*</Label>
                      <Input id="rg-color" value={color} onChange={(e) => setColor(e.target.value)} placeholder="e.g. Red" />
                    </div>
                    <DocumentUpload kind="vehicle" value={vehiclePhoto} onChange={setVehiclePhoto} label="Photo of the vehicle*" />
                  </>
                )}
                {needsRegistration && (
                  <>
                    <div className="space-y-1.5">
                      <Label htmlFor="rg-reg">Registration number*</Label>
                      <Input id="rg-reg" value={registration} onChange={(e) => setRegistration(e.target.value)} placeholder="e.g. LSD-123-AB" />
                    </div>
                    <DocumentUpload kind="registration" value={registrationDoc} onChange={setRegistrationDoc} label="Vehicle registration document*" />
                  </>
                )}
              </CardContent>
            </Card>
            <Card>
              <CardHeader className="pb-3"><CardTitle className="text-base">Government ID</CardTitle></CardHeader>
              <CardContent className="space-y-4">
                <div className="space-y-1.5">
                  <Label>ID type*</Label>
                  <Select value={idType} onValueChange={setIdType}>
                    <SelectTrigger><SelectValue placeholder="Choose" /></SelectTrigger>
                    <SelectContent>{ID_TYPES.map((t) => <SelectItem key={t.value} value={t.value}>{t.label}</SelectItem>)}</SelectContent>
                  </Select>
                </div>
                <DocumentUpload kind="id" value={idPath} onChange={setIdPath} label="Photo or scan of the ID*" />
              </CardContent>
            </Card>
          </>
        )}

        <Button onClick={submit} disabled={!ready || saving} className="w-full" size="lg">
          {saving && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
          Register {isVendor ? 'vendor' : 'rider'}
        </Button>
        {!ready && <p className="text-center text-xs text-muted-foreground">Fill in everything marked * to continue.</p>}
      </div>

      <AddressPickerDialog
        open={pickingAddress}
        onOpenChange={setPickingAddress}
        fixedLabel={isVendor ? 'Store' : 'Home'}
        title={isVendor ? 'Store address' : 'Their home address'}
        description="Search for the address, then drag the map so the pin sits exactly on it."
        onPick={setAddress}
      />
    </AdminPage>
  );
};

export default RegisterUser;
