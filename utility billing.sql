-- Core users (consumers)
CREATE TABLE public.users (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  email text UNIQUE NOT NULL,
  phone text UNIQUE NOT NULL,
  password_hash text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  is_active boolean NOT NULL DEFAULT true,
  assigned_meter_id uuid REFERENCES public.meters(id)  -- defined after meters; you can add FK later
);

-- Staff (operators / admins / auditors)
CREATE TABLE public.staff (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  email text UNIQUE NOT NULL,
  phone text,
  password_hash text NOT NULL,
  role text NOT NULL CHECK (role IN ('admin','operator','auditor','support')),
  is_active boolean NOT NULL DEFAULT true,
  last_login timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- Meters
CREATE TABLE public.meters (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  meter_number text UNIQUE NOT NULL,
  model text,
  installation_address text,
  status text NOT NULL CHECK (status IN ('active','inactive','faulty','maintenance')) DEFAULT 'inactive',
  purchase_date date,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- Meter assignments history
CREATE TABLE public.meter_assignments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  meter_id uuid NOT NULL REFERENCES public.meters(id) ON DELETE CASCADE,
  user_id uuid REFERENCES public.users(id) ON DELETE SET NULL,
  assigned_by uuid REFERENCES public.staff(id),
  assigned_at timestamptz NOT NULL DEFAULT now(),
  unassigned_at timestamptz,
  reason text
);

-- Tariff history (immutable rows per change)
CREATE TABLE public.tariff_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  price_per_kwh numeric(12,4) NOT NULL,
  currency text NOT NULL DEFAULT 'KES',
  effective_from timestamptz NOT NULL,
  effective_to timestamptz,
  created_by uuid REFERENCES public.staff(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  is_active boolean NOT NULL DEFAULT true
);

-- Readings (ingested meter readings)
CREATE TABLE public.readings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  meter_id uuid NOT NULL REFERENCES public.meters(id) ON DELETE CASCADE,
  reading_value numeric(14,4) NOT NULL,
  reading_timestamp timestamptz NOT NULL,
  entered_by uuid REFERENCES public.staff(id), -- nullable for device/automated ingestion
  entry_method text NOT NULL CHECK (entry_method IN ('manual','import','device')) DEFAULT 'manual',
  note text,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_readings_meter_timestamp ON public.readings(meter_id, reading_timestamp DESC);

-- Bills
CREATE TABLE public.bills (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  bill_number text UNIQUE NOT NULL,
  user_id uuid REFERENCES public.users(id) ON DELETE SET NULL,
  meter_id uuid REFERENCES public.meters(id) ON DELETE SET NULL,
  period_start timestamptz NOT NULL,
  period_end timestamptz NOT NULL,
  usage_kwh numeric(14,4) NOT NULL DEFAULT 0,
  tariff_id uuid REFERENCES public.tariff_history(id),
  amount_due numeric(14,2) NOT NULL DEFAULT 0,
  due_date date NOT NULL,
  status text NOT NULL CHECK (status IN ('pending','paid','partial','overdue','cancelled')) DEFAULT 'pending',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  mpesa_checkout_request_id text, -- to store CheckoutRequestID if MPESA used
  payment_reference text
);

CREATE INDEX idx_bills_user_status ON public.bills(user_id, status);

-- Payments
CREATE TABLE public.payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  payment_reference text UNIQUE, -- e.g., MPESA transaction ID
  bill_id uuid REFERENCES public.bills(id) ON DELETE SET NULL,
  user_id uuid REFERENCES public.users(id) ON DELETE SET NULL,
  amount numeric(14,2) NOT NULL,
  currency text NOT NULL DEFAULT 'KES',
  method text NOT NULL CHECK (method IN ('mpesa','cash','card','manual')),
  status text NOT NULL CHECK (status IN ('pending','completed','failed','reversed')) DEFAULT 'pending',
  provider_response jsonb,
  recorded_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_payments_status ON public.payments(status);

-- Financial records / adjustments
CREATE TABLE public.financial_records (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  bill_id uuid REFERENCES public.bills(id),
  payment_id uuid REFERENCES public.payments(id),
  amount numeric(14,2) NOT NULL,
  currency text NOT NULL DEFAULT 'KES',
  type text NOT NULL CHECK (type IN ('payment','adjustment','refund')),
  source text NOT NULL, -- e.g., 'mpesa','cash','manual'
  recorded_by uuid REFERENCES public.staff(id),
  recorded_at timestamptz NOT NULL DEFAULT now(),
  note text
);

-- Reconciliation records
CREATE TABLE public.reconciliation_records (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  payment_id uuid REFERENCES public.payments(id),
  matched_bill_id uuid REFERENCES public.bills(id),
  confidence_score integer NOT NULL DEFAULT 0,
  matched_by text NOT NULL, -- 'system' or staff id
  matched_at timestamptz NOT NULL DEFAULT now(),
  status text NOT NULL CHECK (status IN ('pending','matched','rejected','adjusted')) DEFAULT 'pending',
  note text
);

-- Receipts (store path / URL or binary reference)
CREATE TABLE public.receipts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  bill_id uuid REFERENCES public.bills(id),
  payment_id uuid REFERENCES public.payments(id),
  storage_path text, -- e.g., s3 key or URL
  generated_at timestamptz NOT NULL DEFAULT now()
);

-- Notifications (in-system)
CREATE TABLE public.notifications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid REFERENCES public.users(id),
  type text NOT NULL, -- e.g., 'new_bill','payment_received','usage_alert'
  medium text NOT NULL CHECK (medium IN ('email','inapp','sms')),
  payload jsonb NOT NULL,
  sent_at timestamptz,
  read_at timestamptz
);

-- Audit logs (immutable)
CREATE TABLE public.audit_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  actor_staff_id uuid REFERENCES public.staff(id),
  action_type text NOT NULL,
  resource_type text,
  resource_id text,
  before_state jsonb,
  after_state jsonb,
  reason text,
  ip_address text,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- System settings
CREATE TABLE public.system_settings (
  key text PRIMARY KEY,
  value jsonb NOT NULL,
  description text,
  updated_by uuid REFERENCES public.staff(id),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- Reports cache / materialized summary (optional)
CREATE TABLE public.revenue_summary (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  period_start date NOT NULL,
  period_end date NOT NULL,
  total_revenue numeric(16,2) NOT NULL DEFAULT 0,
  total_payments_count integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- Optional: add constraint triggers for updated_at timestamps (example using a trigger)
CREATE OR REPLACE FUNCTION trigger_set_updated_at()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Attach trigger to tables that have updated_at
CREATE TRIGGER tr_users_updated_at BEFORE UPDATE ON public.users
FOR EACH ROW EXECUTE PROCEDURE trigger_set_updated_at();

CREATE TRIGGER tr_staff_updated_at BEFORE UPDATE ON public.staff
FOR EACH ROW EXECUTE PROCEDURE trigger_set_updated_at();

CREATE TRIGGER tr_bills_updated_at BEFORE UPDATE ON public.bills
FOR EACH ROW EXECUTE PROCEDURE trigger_set_updated_at();

