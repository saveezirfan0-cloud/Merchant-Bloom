"use client";
import { useRef, useState } from "react";
import { Alert, button, input } from "@/components/ui";
import { useFormAction, whenOk } from "@/components/useFormAction";
import type { FormState } from "@/lib/form";

/** Record (when transcription is connected) or type a note. The recording is never stored. */
export function VoiceNote({ action, canRecord }: { action: (p: FormState, fd: FormData) => Promise<FormState>; canRecord: boolean }) {
  const { state, pending, key, form: send } = useFormAction<FormState>(action, {}, whenOk);
  const [recording, setRecording] = useState(false);
  const [err, setErr] = useState("");
  const rec = useRef<MediaRecorder | null>(null);
  const form = useRef<HTMLFormElement>(null);
  const file = useRef<HTMLInputElement>(null);

  async function toggle() {
    if (recording) { rec.current?.stop(); return; }
    try {
      const stream = await navigator.mediaDevices.getUserMedia({ audio: true });
      const chunks: Blob[] = [];
      const r = new MediaRecorder(stream);
      r.ondataavailable = (e) => chunks.push(e.data);
      r.onstop = () => {
        stream.getTracks().forEach((t) => t.stop()); setRecording(false);
        const dt = new DataTransfer(); dt.items.add(new File(chunks, "note.webm", { type: r.mimeType }));
        if (file.current) { file.current.files = dt.files; form.current?.requestSubmit(); file.current.value = ""; }
      };
      rec.current = r; r.start(); setRecording(true); setErr("");
    } catch { setErr("The microphone is blocked. Allow it in your browser, or type the note."); }
  }
  return (
    <form key={key} ref={form} {...send} className="space-y-2">
      <textarea name="transcript" rows={2} className={input} aria-label="Note" placeholder="Call Harbor Cafe about the new terminal next Tuesday" />
      <input ref={file} type="file" name="audio" hidden />
      <div className="flex gap-2">
        <button disabled={pending || recording} className={button("secondary")}>{pending ? "Reading…" : "Propose a task"}</button>
        {canRecord && <button type="button" onClick={toggle} className={button(recording ? "danger" : "ghost")}>{recording ? "Stop" : "Record"}</button>}
      </div>
      {(err || state.error) && <Alert tone="red">{err || state.error}</Alert>}
      {state.ok && <Alert tone="green">{state.ok}</Alert>}
    </form>
  );
}
