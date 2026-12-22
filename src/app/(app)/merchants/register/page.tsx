import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Field, Select } from "@/components/fields";
import { Card, PageHeader, TextLink } from "@/components/ui";
import { options } from "@/lib/links";
import { PRODUCTS } from "@/lib/lists";
import { partnerOptions, programOptions, team } from "@/lib/people";
import { today } from "@/lib/time";
import { registerAccount } from "../../applications/actions";

export const metadata: Metadata = { title: "Register an issued MID" };

export default async function Register() {
  await requireRole("owner", "staff");
  const [programs, entities, { data: sites }, partners, people] = await Promise.all([programOptions(), options("legal_entity"), (await createClient()).from("sites").select("id, name, city").is("merged_into", null).order("name").limit(1000), partnerOptions(), team()]);
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/applications">← Applications</TextLink>} title="Register an issued MID" description="For an account that did not start as an application here. If there is an application, register the MID on it so its history stays together." />
      <Card><ActionForm action={registerAccount} submit="Create the account"><div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
        <Field label="MID, exactly as issued" name="mid" required autoComplete="off" hint="Keep leading zeros" /><Field label="Proof of issue" name="issuance_ref" required minLength={3} placeholder="Welcome letter reference" /><Field label="Issued on" type="date" name="opened_on" defaultValue={today()} />
        <Field label="Trading name (DBA)" name="dba_name" required minLength={2} /><Field label="Program"><Select name="program_id" required empty="Choose…" options={programs.map((p) => [p.id, p.label] as const)} /></Field><Field label="Product"><Select name="product" options={PRODUCTS} defaultValue="card" /></Field>
        <Field label="Company"><Select name="legal_entity_id" empty="Not set yet" options={entities} /></Field><Field label="Location"><Select name="site_id" empty="Not set yet" options={(sites ?? []).map((x) => [x.id, [x.name, x.city].filter(Boolean).join(", ")] as const)} /></Field><Field label="ISO"><Select name="iso_partner_id" empty="None" options={partners.iso} /></Field><Field label="Assigned to"><Select name="assigned_to" empty="No one yet" options={people.options} /></Field></div></ActionForm></Card>
    </>
  );
}
