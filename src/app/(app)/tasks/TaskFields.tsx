import { Field, Select } from "@/components/fields";
import { Badge } from "@/components/ui";

const PRIORITIES = ["low", "normal", "high", "urgent"] as const;
const REMINDERS = [["15", "15 minutes before"], ["60", "1 hour before"], ["240", "4 hours before"], ["1440", "1 day before"], ["2880", "2 days before"], ["10080", "1 week before"]] as const;
const REPEATS = [["none", "Never"], ["daily", "Daily"], ["weekly", "Weekly"], ["monthly", "Monthly"]] as const;

export const PriorityBadge = ({ value }: { value?: string | null }) => (value === "urgent" || value === "high" ? <Badge tone={value === "urgent" ? "red" : "amber"}>{value}</Badge> : value === "low" ? <Badge>low</Badge> : null);

/** Priority, reminder and repeats: the same choices wherever a task is made or changed. */
export function TaskFields({ priority = "normal", remind, recurrence = "none" }: { priority?: string; remind?: number | null; recurrence?: string }) {
  return (
    <>
      <div className="grid grid-cols-2 gap-2">
        <Field label="Priority"><Select name="priority" options={PRIORITIES} defaultValue={priority} /></Field>
        <Field label="Reminder"><Select name="remind_minutes" empty="Usual" options={REMINDERS} defaultValue={remind == null ? "" : String(remind)} /></Field>
      </div>
      <Field label="Repeats" hint="A repeating task needs a due date. Each date is its own task; changing one leaves the others alone."><Select name="recurrence" options={REPEATS} defaultValue={recurrence} /></Field>
    </>
  );
}
