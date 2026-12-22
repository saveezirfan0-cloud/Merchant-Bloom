"use server";
import { requireRole } from "@/lib/auth";
import { type FormState, rpc, str } from "@/lib/form";

export async function askQuestion(lineId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("iso");
  return rpc("ask_line_question", { p_line_id: lineId, p_question: str(fd, "question", 1000) }, "Sent. The answer will appear here.", [`/residuals/${lineId}`]);
}
export async function answerQuestion(id: number, lineId: string, _p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("owner", "staff");
  return rpc("answer_line_question", { p_id: id, p_answer: str(fd, "answer", 2000) }, "Answered. The partner can see it on their statement line.", ["/questions", `/residuals/${lineId}`]);
}
