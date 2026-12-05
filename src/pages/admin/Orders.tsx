import { Link } from 'react-router-dom';
import { ClipboardPlus, Package } from 'lucide-react';
import AdminPage from '@/components/admin/AdminPage';
import AdminOrdersList from '@/components/admin/orders/AdminOrdersList';
import { Button } from '@/components/ui/button';

const AdminOrders = () => (
  <AdminPage
    title="Orders"
    icon={Package}
    description="Customer orders, vendors' rider requests, Cydex Express and manual logs of WhatsApp orders. Open one for the full details and actions."
    actions={
      <Button asChild size="sm">
        <Link to="/admin/orders/new"><ClipboardPlus className="mr-1.5 h-4 w-4" /> Add order manually</Link>
      </Button>
    }
  >
    <AdminOrdersList />
  </AdminPage>
);

export default AdminOrders;
