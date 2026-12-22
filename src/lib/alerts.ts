/** What a desktop notice says. Only the kind of thing: names and details stay behind the sign-in. */
const PREVIEW: Record<string, string> = {
  task_assigned: "You have a new assignment", task_changed: "An assignment has changed", task_request: "Someone asks for a change", task_decision: "Your request was decided", task_submitted: "Work is ready for your review",
  task_reminder: "A deadline is close", task_overdue: "Something is overdue", case_overdue: "Something is overdue", meeting_reminder: "A meeting starts soon", meeting_missed: "A meeting needs an outcome", meeting_outcome: "A meeting needs an outcome", meeting_absent: "A meeting was missed",
};
export const preview = (kind: string) => PREVIEW[kind] ?? "You have a new alert";
/** Delivery, which is not the same as reading. */
export const DELIVERY: Record<string, string> = { "desktop:unknown": "sent to the screen, not confirmed", "desktop:shown": "shown on screen", "desktop:failed": "could not be shown on screen", "email:queued": "e-mail waiting", "email:sent": "e-mailed", "email:simulated": "e-mail simulated", "email:failed": "e-mail failed" };
