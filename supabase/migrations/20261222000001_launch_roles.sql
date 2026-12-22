-- V5.3 Launch: read-only accountant role (B4) and merchant self-service role (C6).
-- Own migration: a new enum value cannot be used in the transaction that adds it.
alter type public.app_role add value if not exists 'cpa';
alter type public.app_role add value if not exists 'merchant';
