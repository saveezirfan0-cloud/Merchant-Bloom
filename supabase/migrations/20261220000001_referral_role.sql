-- V5.3 Wave 1 (A3): referral partners get their own read-only role.
-- Kept in its own migration: a new enum value cannot be used in the same
-- transaction that adds it.
alter type public.app_role add value if not exists 'referral';
