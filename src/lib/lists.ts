/** Fixed choices used on more than one screen. The database checks the same values. */
export const ENTITY_TYPES = [["sole_proprietor", "Sole proprietor"], ["partnership", "Partnership"], ["corporation", "Corporation"], ["llc", "LLC"], ["nonprofit", "Nonprofit"], ["government", "Government"]] as const;
export const PRODUCTS = [["card", "Card processing"], ["ach", "ACH"], ["gift", "Gift cards"], ["cash_discount", "Cash discount"], ["other", "Other"]] as const;
export const MODULES = ["merchants", "applications", "cases", "partners", "residuals", "money", "pricing", "documents", "equipment"] as const;
export const ACTIONS = ["view", "edit", "send", "export"] as const;
export const PROOFS = [["bank_proof", "Bank proof"], ["id", "Identity check"], ["license", "License"], ["statement", "Processing statement"], ["tax_form", "Tax form"], ["site_photo", "Site photo"], ["other", "Other"]] as const;
/** What a new employee gets unless the owner changes it. Sending and exporting are never included. */
export const STANDARD = MODULES.flatMap((m) => [`${m}:view`, `${m}:edit`]);
