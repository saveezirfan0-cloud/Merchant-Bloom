export type AppRole = "owner" | "staff" | "iso" | "referral" | "cpa" | "merchant";

export type Profile = {
  id: string;
  email: string;
  full_name: string | null;
  role: AppRole | null;
  iso_partner_id: string | null;
  referral_partner_id?: string | null;
  merchant_id?: string | null;
  is_designated_owner?: boolean;
  active: boolean;
  must_change_password: boolean;
  created_at: string;
};

export type IsoPartner = {
  id: string;
  name: string;
  code: string;
  contact_name: string | null;
  contact_email: string | null;
  default_split_pct: number;
  brand_name?: string | null;
  brand_color?: string | null;
  created_at: string;
};

export type Merchant = {
  id: string;
  mid: string;
  dba_name: string;
  legal_name: string | null;
  iso_partner_id: string | null;
  processor: string | null;
  status: "pending" | "active" | "inactive" | "closed";
  split_pct_override: number | null;
  contact_name: string | null;
  contact_email: string | null;
  contact_phone: string | null;
  city: string | null;
  state: string | null;
  opened_on: string | null;
  processor_id?: string | null;
  program_id?: string | null;
  location_name?: string | null;
  assigned_to?: string | null;
  source?: string | null;
  documents_due?: string | null;
  last_contact_at?: string | null;
  next_action?: string | null;
  next_action_due?: string | null;
  house_approved?: boolean;
  restricted?: boolean;
  referral_partner_id?: string | null;
  originated_by?: string | null;
  merged_into: string | null;
  closed_on: string | null;
  suspended_on: string | null;
  live_since: string | null;
  legal_entity_id: string | null;
  site_id: string | null;
  created_at: string;
  updated_at: string;
};

export type ResidualRow = {
  id: string;
  import_id: string;
  merchant_id: string;
  mid: string;
  dba_name: string;
  iso_partner_id: string | null;
  iso_partner_name: string | null;
  iso_partner_code: string | null;
  processor: string;
  period: string;
  volume: number | null;
  transactions: number | null;
  split_pct: number;
  original_amount: number;
  current_amount: number;
  correction_count: number;
  last_corrected_at: string | null;
  iso_payout: number;
  /** null for ISO users: the database hides it from them */
  house_net: number | null;
  created_at: string;
  source_row: number | null;
  /** e.g. "residual", "monthly fee", "adjustment": one MID can have several per month */
  line_type: string;
};

export type ImportIssue = { row: number | null; mid: string | null; type: string; message: string };
/** Everything except the row notes, which can name concealed accounts and come from import_issues(). */
export const importColumns = "id, file_name, file_sha256, processor, period, total_rows, inserted_rows, duplicate_rows, error_rows, new_merchants, inserted_amount, imported_by, created_at, voided_at, voided_by, void_reason, processor_id, layout_id, layout_version, headers, control_total, held_rows, held_amount, revision_rows";
export type ResidualImport = {
  id: string;
  file_name: string;
  file_sha256: string;
  processor: string;
  period: string;
  total_rows: number;
  inserted_rows: number;
  duplicate_rows: number;
  error_rows: number;
  new_merchants: number;
  inserted_amount: number;
  imported_by: string | null;
  created_at: string;
  voided_at: string | null;
  voided_by: string | null;
  void_reason: string | null;
};

export type Correction = {
  id: number;
  residual_line_id: string;
  previous_amount: number;
  corrected_amount: number;
  reason: string;
  created_by: string | null;
  created_at: string;
};

export type RequestStatus = "pending" | "approved" | "rejected" | "cancelled";

export type CorrectionRequest = {
  id: number;
  residual_line_id: string;
  amount_at_request: number;
  proposed_amount: number;
  reason: string;
  status: RequestStatus;
  requested_by: string | null;
  requested_at: string;
  decided_by: string | null;
  decided_at: string | null;
  decision_note: string | null;
  correction_id: number | null;
};

export type MerchantChangeRequest = {
  id: number;
  merchant_id: string;
  change_iso: boolean;
  old_iso_partner_id: string | null;
  new_iso_partner_id: string | null;
  change_split: boolean;
  old_split_pct_override: number | null;
  new_split_pct_override: number | null;
  reason: string;
  status: RequestStatus;
  requested_by: string | null;
  requested_at: string;
  decided_by: string | null;
  decided_at: string | null;
  decision_note: string | null;
};
