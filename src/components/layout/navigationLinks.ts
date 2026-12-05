
import { 
  BarChart3, Bell, Bike, Boxes, Home, Package, Wallet, Recycle, User, Settings, Users, ShieldCheck, Navigation,
  Banknote, Mail, ScrollText, Shield, SlidersHorizontal, Star, TicketPercent, Zap, Megaphone, Trophy, Inbox, Headset, HandCoins } from 'lucide-react';

interface SidebarLink {
  name: string;
  href: string;
  icon: React.ElementType;
}

/**
 * Get navigation links based on user role. Riders on an active hire purchase
 * plan also get Repayments.
 */
export const getNavLinks = (
  userRole: 'CUSTOMER' | 'RIDER' | 'VENDOR' | 'ADMIN',
  options: { repayments?: boolean } = {},
): SidebarLink[] => {
  switch (userRole) {
    case 'CUSTOMER':
      return [
        { name: 'Home', href: '/customer', icon: Home },
        { name: 'Orders', href: '/customer/orders', icon: Package },
        { name: 'Notifications', href: '/customer/notifications', icon: Bell },
        { name: 'Cydex Express', href: '/customer/express', icon: Zap },
        { name: 'Wallet', href: '/customer/wallet', icon: Wallet },
        { name: 'Rewards', href: '/customer/rewards', icon: Trophy },
        // { name: 'Recycling', href: '/customer/recycling', icon: Recycle },
        { name: 'Support', href: '/customer/support', icon: Headset },
        { name: 'Profile', href: '/customer/profile', icon: User },
      ];
    case 'RIDER':
      return [
        { name: 'Dashboard', href: '/rider', icon: Home },
        { name: 'Available Orders', href: '/rider/available', icon: Package },
        { name: 'Current Deliveries', href: '/rider/current', icon: Navigation },
        { name: 'Notifications', href: '/rider/notifications', icon: Bell },
        { name: 'Earnings', href: '/rider/earnings', icon: Wallet },
        ...(options.repayments ? [{ name: 'Repayments', href: '/rider/repayments', icon: HandCoins }] : []),
        { name: 'Support', href: '/rider/support', icon: Headset },
        { name: 'Profile', href: '/rider/profile', icon: User },
      ];
    case 'VENDOR':
      return [
        { name: 'Dashboard', href: '/vendor', icon: Home },
        { name: 'Orders', href: '/vendor/orders', icon: Package },
        { name: 'Products', href: '/vendor/products', icon: Boxes },
        { name: 'Request Rider', href: '/vendor/rider-requests', icon: Bike },
        { name: 'Notifications', href: '/vendor/notifications', icon: Bell },
        { name: 'Wallet', href: '/vendor/wallet', icon: Wallet },
        { name: 'Rewards', href: '/vendor/rewards', icon: Trophy },
        // { name: 'Recycling', href: '/vendor/recycling', icon: Recycle },
        { name: 'Support', href: '/vendor/support', icon: Headset },
        { name: 'Settings', href: '/vendor/settings', icon: Settings },
      ];
    case 'ADMIN':
      return [
        { name: 'Overview', href: '/admin', icon: Home },
        { name: 'Metrics', href: '/admin/metrics', icon: BarChart3 },
        { name: 'Orders', href: '/admin/orders', icon: Package },
        { name: 'Money', href: '/admin/payments', icon: Banknote },
        { name: 'Users', href: '/admin/users', icon: Users },
        { name: 'Verifications', href: '/admin/verifications', icon: ShieldCheck },
        { name: 'Reviews', href: '/admin/reviews', icon: Star },
        { name: 'Pricing', href: '/admin/pricing', icon: SlidersHorizontal },
        { name: 'Riders & vehicles', href: '/admin/vehicles', icon: Bike },
        { name: 'Promotions', href: '/admin/promotions', icon: TicketPercent },
        { name: 'Rewards', href: '/admin/rewards', icon: Trophy },
        { name: 'Hire-purchase', href: '/admin/hire-purchase', icon: HandCoins },
        { name: 'Broadcasts', href: '/admin/broadcasts', icon: Megaphone },
        { name: 'Support', href: '/admin/support', icon: Headset },
        { name: 'Messages', href: '/admin/messages', icon: Inbox },
        { name: 'Notifications', href: '/admin/notifications', icon: Bell },
        { name: 'Emails', href: '/admin/emails', icon: Mail },
        { name: 'Activity log', href: '/admin/activity', icon: ScrollText },
        { name: 'Security', href: '/admin/security', icon: Shield },
      ];
    default:
      return [];
  }
};

/**
 * Get user role title for display
 */
export const getRoleTitle = (userRole: string): string => {
  switch (userRole) {
    case 'CUSTOMER':
      return 'Customer';
    case 'RIDER':
      return 'Rider';
    case 'VENDOR':
      return 'Vendor';
    case 'ADMIN':
      return 'Administrator';
    default:
      return '';
  }
};

/**
 * The account page for the profile menu: customers and riders have a Profile
 * page, vendors keep theirs under Settings, and admins have neither (null)
 */
export const getAccountLink = (userRole: string): { href: string; label: string } | null => {
  const role = userRole.toLowerCase();
  if (role === 'customer' || role === 'rider') return { href: `/${role}/profile`, label: 'Profile' };
  if (role === 'vendor') return { href: '/vendor/settings', label: 'Settings' };
  return null;
};
