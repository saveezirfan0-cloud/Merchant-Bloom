/** Fixed choices used on more than one screen. The database checks the same values. */
export const ENTITY_TYPES = [["sole_proprietor", "Sole proprietor"], ["partnership", "Partnership"], ["corporation", "Corporation"], ["llc", "LLC"], ["nonprofit", "Nonprofit"], ["government", "Government"]] as const;
export const PRODUCTS = [["card", "Card processing"], ["ach", "ACH"], ["gift", "Gift cards"], ["cash_discount", "Cash discount"], ["other", "Other"]] as const;
export const MODULES = ["merchants", "applications", "cases", "partners", "residuals", "money", "pricing", "documents", "equipment"] as const;
export const ACTIONS = ["view", "edit", "send", "export"] as const;
export const PROOFS = [["bank_proof", "Bank proof"], ["id", "Identity check"], ["license", "License"], ["statement", "Processing statement"], ["tax_form", "Tax form"], ["site_photo", "Site photo"], ["other", "Other"]] as const;
/** What a new employee gets unless the owner changes it. Sending and exporting are never included. */
export const STANDARD = MODULES.flatMap((m) => [`${m}:view`, `${m}:edit`]);
/** Where an application stands. Approved is not live: live needs verified activity. */
export const BUCKETS = [["preparing", "Preparing"], ["received_not_submitted", "Received, not submitted"], ["with_processor", "With processor"], ["pending_issuance", "Approved, no MID yet"], ["approved_not_live", "MID issued, never live"], ["unverified", "Activity not verified"], ["live", "Live"], ["suspended", "Suspended"], ["closed", "Closed"], ["declined", "Declined"], ["withdrawn_before", "Withdrawn before submission"], ["withdrawn_after", "Withdrawn after submission"]] as const;
export const bucketLabel = (b: string) => BUCKETS.find((x) => x[0] === b)?.[1] ?? b.replace(/_/g, " ");
export const bucketTone = (b: string) => (b === "live" ? "green" : ["declined", "closed"].includes(b) ? "red" : ["withdrawn_before", "withdrawn_after"].includes(b) ? "gray" : ["pending_issuance", "approved_not_live", "unverified", "suspended"].includes(b) ? "amber" : "blue") as "green" | "red" | "gray" | "amber" | "blue";
/** The steps the database allows from each status. */
export const NEXT_STATUS: Record<string, string[]> = {
  draft: ["prospect", "received", "incomplete", "pre_submitted", "withdrawn_before"], prospect: ["received", "incomplete", "pre_submitted", "withdrawn_before"], received: ["incomplete", "pre_submitted", "withdrawn_before"],
  incomplete: ["received", "pre_submitted", "withdrawn_before"], pre_submitted: ["submitted", "incomplete", "withdrawn_before"], submitted: ["underwriting", "approved", "declined", "withdrawn_after"], underwriting: ["approved", "declined", "withdrawn_after"], approved: ["withdrawn_after"],
};
export const FIELD_TYPES = [["text", "Text"], ["long", "Long text"], ["number", "Number"], ["percent", "Percent"], ["money", "Money"], ["date", "Date"], ["select", "Choice"], ["yesno", "Yes or no"], ["reference", "Vault reference"]] as const;
export const RULE_KINDS = [["state", "States"], ["entity_type", "Business types"], ["mcc", "MCC codes"], ["channel", "Channel or entry field"], ["product", "Products"], ["equipment", "Equipment"], ["license", "License needed"], ["max_chargeback_pct", "Highest chargeback %"], ["max_ticket", "Highest ticket"], ["reserve", "Reserve"], ["settlement", "Settlement"], ["fee", "Fee"], ["other", "Other"]] as const;
export const FEES = [["discount", "Discount rate"], ["err_surcharge", "Downgrade surcharge"], ["authorization", "Authorization, each"], ["batch", "Batch, each"], ["return_item", "Return, each"], ["chargeback", "Chargeback, each"], ["system", "System fee, each"], ["gateway_item", "Gateway, each"], ["monthly", "Monthly fee"], ["statement", "Statement fee"], ["pci", "PCI fee"], ["gateway_monthly", "Gateway, monthly"], ["minimum", "Monthly minimum"], ["ach", "ACH, each"], ["ach_return", "ACH return"], ["ach_unauthorized", "ACH unauthorized"], ["ach_notice", "ACH notice"]] as const;
export const BRANDS = [["any", "Any brand"], ["visa", "Visa"], ["mastercard", "Mastercard"], ["discover", "Discover"], ["amex", "Amex"], ["debit_network", "Debit network"]] as const;
export const CARDS = [["any", "Any card"], ["credit", "Credit"], ["debit", "Debit"]] as const;
export const TIERS = [["any", "Any tier"], ["qualified", "Qualified"], ["mid", "Mid-qualified"], ["nonqualified", "Non-qualified"]] as const;
export const MODELS = [["interchange_plus", "Interchange plus"], ["flat", "Flat"], ["tiered", "Tiered"], ["err", "Enhanced recover reduced (ERR)"]] as const;
