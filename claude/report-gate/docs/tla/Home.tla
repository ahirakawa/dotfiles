---------------------------- MODULE Home ----------------------------
(***************************************************************************)
(* Model of the report-gate Home page.                                     *)
(*                                                                         *)
(* Hooks append events to one log. The page derives each session's state  *)
(* from the log, polls it (so the human sees a stale view), and lets the  *)
(* human resolve or kill a stopped session. The kill button signals the   *)
(* claude process recorded at session start.                              *)
(*                                                                         *)
(* The kill button is two steps: the server checks the log and the pid,  *)
(* then signals. UseLock = TRUE models the server holding, between the    *)
(* two steps, the same lock that hooks take to append. The lock blocks    *)
(* appends only; claude can still die in between. We assume the OS does  *)
(* not hand the pid to another process within that window (pids are      *)
(* allocated in order and wrap at 99999; the window is milliseconds).     *)
(*                                                                         *)
(* A turn can end while subagents or background commands still run, or   *)
(* a ScheduleWakeup is pending. report-gate stop then marks the stop line *)
(* (bg = TRUE) and the session waits ("bgwait") until the background work *)
(* reports back and Claude Code starts a new turn on its own, with no     *)
(* UserPromptSubmit hook. The server must refuse resolve and kill there.  *)
(*                                                                         *)
(* Every stop line also carries the agent's Home line: whether the human  *)
(* has something to do (a = "yes" / "no"), or "unknown" when the line is  *)
(* missing or malformed. The page puts "yes" and "unknown" stops with the *)
(* rows that wait for a human, and "no" stops below them.                *)
(***************************************************************************)
EXTENDS Naturals, Sequences

CONSTANTS Sessions, MaxLog, UseLock

VARIABLES
    log,      \* sequence of events; the index of an event is its ts
    phase,    \* what each session is really doing
    proc,     \* what process holds the pid recorded for the session
    view,     \* derived state of each session at the last poll
    pending,  \* the session whose kill was checked but not yet signalled
    lock,     \* "free", or the session whose kill holds the append lock
    badKill,  \* ghost: a signal reached a working session
    badProc,  \* ghost: a signal reached a process other than the recorded claude
    badBg     \* ghost: a signal reached a session waiting on background work

vars == <<log, phase, proc, view, pending, lock, badKill, badProc, badBg>>

Phases == {"none", "idle", "submitting", "working", "permission",
           "stopping", "waiting", "bgwait", "ended"}

Ev(s, e, d, res) == [s |-> s, e |-> e, d |-> d, res |-> res, bg |-> FALSE, a |-> "unknown"]

\* A stop line; bg is TRUE when the agent still waits on background work, and a
\* is the attention from the agent's Home line.
StopEv(s, d, bg, a) == [s |-> s, e |-> "stop", d |-> d, res |-> 0, bg |-> bg, a |-> a]

Attentions == {"yes", "no", "unknown"}

(***************************************************************************)
(* Deriving a session's state from the log. This is what the Rust reducer *)
(* implements.                                                             *)
(***************************************************************************)
InitAcc == [st |-> "none", lastStop |-> 0, dec |-> 0, att |-> "unknown"]

Step(acc, ev, i) ==
    CASE ev.e = "start"      -> [st |-> "idle", lastStop |-> 0, dec |-> 0, att |-> "unknown"]
      [] ev.e = "prompt"     -> [acc EXCEPT !.st = "working"]
      [] ev.e = "permission" -> [acc EXCEPT !.st = "permission"]
      [] ev.e = "stop"       -> [st |-> IF ev.bg THEN "background" ELSE "stopped",
                                 lastStop |-> i, dec |-> ev.d, att |-> ev.a]
      [] ev.e = "resolved"   ->
            IF acc.st = "stopped" /\ ev.res = acc.lastStop
            THEN [acc EXCEPT !.st = "resolved"] ELSE acc
      [] ev.e = "kill"       ->
            IF acc.st = "stopped" /\ ev.res = acc.lastStop
            THEN [acc EXCEPT !.st = "ended"] ELSE acc
      [] ev.e = "end"        -> [acc EXCEPT !.st = "ended"]

RECURSIVE Fold(_, _, _)
Fold(s, L, i) ==
    IF i = 0 THEN InitAcc
    ELSE LET acc == Fold(s, L, i - 1)
         IN IF L[i].s = s THEN Step(acc, L[i], i) ELSE acc

Derive(s, L) == Fold(s, L, Len(L))

Shown(a) == a.st \in {"working", "permission", "stopped", "background"}

\* The upper tier of the page: rows that wait for a human.
WaitsTier(a) ==
    \/ a.st = "permission"
    \/ a.st = "stopped" /\ (a.dec > 0 \/ a.att \in {"yes", "unknown"})

RECURSIVE LastIdx(_, _, _)
LastIdx(s, L, i) ==
    IF i = 0 THEN 0 ELSE IF L[i].s = s THEN i ELSE LastIdx(s, L, i - 1)

(***************************************************************************)
(* Actions                                                                 *)
(***************************************************************************)
CanAppend == Len(log) < MaxLog

\* Hooks and the resolve button take the append lock.
Free == lock = "free"

Append1(ev) == log' = Append(log, ev)

\* claude starts (or restarts after it ended) and the SessionStart hook
\* records its pid.
Start(s) ==
    /\ phase[s] \in {"none", "ended"}
    /\ CanAppend /\ Free
    /\ Append1(Ev(s, "start", 0, 0))
    /\ phase' = [phase EXCEPT ![s] = "idle"]
    /\ proc' = [proc EXCEPT ![s] = "claude"]
    /\ UNCHANGED <<view, pending, lock, badKill, badProc, badBg>>

\* The human sends a prompt. The UserPromptSubmit hook has not appended yet.
Submit(s) ==
    /\ phase[s] \in {"idle", "waiting", "bgwait"}
    /\ phase' = [phase EXCEPT ![s] = "submitting"]
    /\ UNCHANGED <<log, proc, view, pending, lock, badKill, badProc, badBg>>

\* The UserPromptSubmit hook appends; only then does the model start working.
PromptHook(s) ==
    /\ phase[s] = "submitting"
    /\ CanAppend /\ Free
    /\ Append1(Ev(s, "prompt", 0, 0))
    /\ phase' = [phase EXCEPT ![s] = "working"]
    /\ UNCHANGED <<proc, view, pending, lock, badKill, badProc, badBg>>

\* A tool needs permission; the Notification hook appends.
NeedPermission(s) ==
    /\ phase[s] = "working"
    /\ CanAppend /\ Free
    /\ Append1(Ev(s, "permission", 0, 0))
    /\ phase' = [phase EXCEPT ![s] = "permission"]
    /\ UNCHANGED <<proc, view, pending, lock, badKill, badProc, badBg>>

\* The human approves in the terminal. No hook reports it.
Approve(s) ==
    /\ phase[s] = "permission"
    /\ phase' = [phase EXCEPT ![s] = "working"]
    /\ UNCHANGED <<log, proc, view, pending, lock, badKill, badProc, badBg>>

\* The model finishes its turn; the Stop hook (report-gate stop) runs next.
Finish(s) ==
    /\ phase[s] = "working"
    /\ phase' = [phase EXCEPT ![s] = "stopping"]
    /\ UNCHANGED <<log, proc, view, pending, lock, badKill, badProc, badBg>>

\* report-gate blocks the stop: the model keeps working, nothing is appended.
StopBlocked(s) ==
    /\ phase[s] = "stopping"
    /\ phase' = [phase EXCEPT ![s] = "working"]
    /\ UNCHANGED <<log, proc, view, pending, lock, badKill, badProc, badBg>>

\* report-gate lets the model stop and appends one stop line, with the number
\* of decisions from the report (0 when there is no report).
StopPassed(s) ==
    /\ phase[s] = "stopping"
    /\ CanAppend /\ Free
    /\ \E d \in {0, 1}, a \in Attentions : Append1(StopEv(s, d, FALSE, a))
    /\ phase' = [phase EXCEPT ![s] = "waiting"]
    /\ UNCHANGED <<proc, view, pending, lock, badKill, badProc, badBg>>

\* report-gate lets the model stop while background work is still running (or a
\* wakeup is pending), and marks the stop line.
StopBackground(s) ==
    /\ phase[s] = "stopping"
    /\ CanAppend /\ Free
    /\ \E d \in {0, 1}, a \in Attentions : Append1(StopEv(s, d, TRUE, a))
    /\ phase' = [phase EXCEPT ![s] = "bgwait"]
    /\ UNCHANGED <<proc, view, pending, lock, badKill, badProc, badBg>>

\* The background work reports back (or the wakeup fires). Claude Code starts a
\* turn by itself; no hook appends.
BgDone(s) ==
    /\ phase[s] = "bgwait"
    /\ phase' = [phase EXCEPT ![s] = "working"]
    /\ UNCHANGED <<log, proc, view, pending, lock, badKill, badProc, badBg>>

\* The human quits claude normally; the SessionEnd hook appends.
End(s) ==
    /\ phase[s] \in {"idle", "waiting", "bgwait"}
    /\ CanAppend /\ Free
    /\ Append1(Ev(s, "end", 0, 0))
    /\ phase' = [phase EXCEPT ![s] = "ended"]
    /\ proc' = [proc EXCEPT ![s] = "none"]
    /\ UNCHANGED <<view, pending, lock, badKill, badProc, badBg>>

\* claude dies without the SessionEnd hook.
Crash(s) ==
    /\ phase[s] \notin {"none", "ended"}
    /\ phase' = [phase EXCEPT ![s] = "ended"]
    /\ proc' = [proc EXCEPT ![s] = "none"]
    /\ UNCHANGED <<log, view, pending, lock, badKill, badProc, badBg>>

\* The OS gives the dead claude's pid to an unrelated process.
Reuse(s) ==
    /\ proc[s] = "none"
    /\ pending # s   \* assumption: no pid reuse between check and signal
    /\ proc' = [proc EXCEPT ![s] = "other"]
    /\ UNCHANGED <<log, phase, view, pending, lock, badKill, badProc, badBg>>

\* The page polls the server.
Poll ==
    /\ view' = [s \in Sessions |-> Derive(s, log)]
    /\ UNCHANGED <<log, phase, proc, pending, lock, badKill, badProc, badBg>>

\* Rows the human can press resolve or kill on. The page shows the buttons only
\* on stopped rows, but the server must not rely on that, so the model lets the
\* human press them on background rows too.
Pressable(s) == view[s].st \in {"stopped", "background"}

\* States in which the server's kill check passes.
Killable == {"stopped"}

\* The human presses resolve on a row the stale view shows. The server refuses
\* a session waiting on background work; otherwise it appends, and the reducer
\* ignores the line if the stop is no longer current.
Resolve(s) ==
    /\ Pressable(s)
    /\ Derive(s, log).st # "background"
    /\ CanAppend /\ Free
    /\ Append1(Ev(s, "resolved", 0, view[s].lastStop))
    /\ UNCHANGED <<phase, proc, view, pending, lock, badKill, badProc, badBg>>

\* The server's check: the log still shows the stop the human saw, and the
\* recorded pid still belongs to that claude (same command, same start time).
KillOk(s, res) ==
    /\ Derive(s, log).st \in Killable
    /\ Derive(s, log).lastStop = res
    /\ proc[s] = "claude"

KillCheck(s) ==
    /\ Pressable(s)
    /\ pending = "none" /\ Free
    /\ KillOk(s, view[s].lastStop)
    /\ pending' = s
    /\ lock' = IF UseLock THEN s ELSE "free"
    /\ UNCHANGED <<log, phase, proc, view, badKill, badProc, badBg>>

\* kill(2): if claude already died, the signal goes nowhere (ESRCH).
KillSignal(s) ==
    /\ pending = s
    /\ CanAppend
    /\ Append1(Ev(s, "kill", 0, view[s].lastStop))
    /\ badKill' = (badKill \/ phase[s] = "working")
    /\ badProc' = (badProc \/ proc[s] = "other")
    /\ badBg' = (badBg \/ phase[s] = "bgwait")
    /\ phase' = [phase EXCEPT ![s] = "ended"]
    /\ proc' = [proc EXCEPT ![s] = IF proc[s] = "claude" THEN "none" ELSE proc[s]]
    /\ pending' = "none"
    /\ lock' = "free"
    /\ UNCHANGED view

Init ==
    /\ log = <<>>
    /\ phase = [s \in Sessions |-> "none"]
    /\ proc = [s \in Sessions |-> "none"]
    /\ view = [s \in Sessions |-> InitAcc]
    /\ pending = "none"
    /\ lock = "free"
    /\ badKill = FALSE
    /\ badProc = FALSE
    /\ badBg = FALSE

Next ==
    \/ Poll
    \/ \E s \in Sessions :
        \/ Start(s) \/ Submit(s) \/ PromptHook(s) \/ NeedPermission(s)
        \/ Approve(s) \/ Finish(s) \/ StopBlocked(s) \/ StopPassed(s)
        \/ StopBackground(s) \/ BgDone(s)
        \/ End(s) \/ Crash(s) \/ Reuse(s) \/ Resolve(s)
        \/ KillCheck(s) \/ KillSignal(s)

Spec == Init /\ [][Next]_vars

(***************************************************************************)
(* Properties                                                              *)
(***************************************************************************)
TypeOK ==
    /\ phase \in [Sessions -> Phases]
    /\ proc \in [Sessions -> {"none", "claude", "other"}]
    /\ pending \in Sessions \cup {"none"}
    /\ lock \in Sessions \cup {"free"}
    /\ badKill \in BOOLEAN
    /\ badProc \in BOOLEAN
    /\ badBg \in BOOLEAN

\* A session whose last event is a prompt is shown.
PromptShown ==
    \A s \in Sessions :
        LET i == LastIdx(s, log, Len(log))
        IN (i > 0 /\ log[i].e = "prompt") => Shown(Derive(s, log))

\* The decisions shown belong to the current stop.
DecisionsCurrent ==
    \A s \in Sessions :
        Derive(s, log).st \in {"stopped", "background"} =>
            Derive(s, log).dec = log[Derive(s, log).lastStop].d

\* The attention shown belongs to the current stop.
AttentionCurrent ==
    \A s \in Sessions :
        Derive(s, log).st \in {"stopped", "background"} =>
            Derive(s, log).att = log[Derive(s, log).lastStop].a

\* A session stopped (not in the background) whose current stop line says the
\* human has something to do, or says nothing readable, is in the upper tier.
NeedsHumanOnTop ==
    \A s \in Sessions :
        LET acc == Derive(s, log)
        IN (acc.st = "stopped" /\ log[acc.lastStop].a # "no") => WaitsTier(acc)

\* No signal reaches a working session.
NoKillWorking == ~badKill

\* No signal reaches a process other than the recorded claude.
NoKillOther == ~badProc

\* No signal reaches a session waiting on background work.
NoKillBackground == ~badBg

\* A resolved session stays hidden until a new prompt or start is appended.
ResolvedStaysHidden ==
    [][\A s \in Sessions :
        Derive(s, log).st = "resolved" =>
            \/ ~Shown(Derive(s, log'))
            \/ /\ Len(log') > Len(log)
               /\ log'[Len(log')].s = s
               /\ log'[Len(log')].e \in {"prompt", "start"}]_vars

\* An accepted kill (the kill line is appended) is for the stop that is current in the log
\* at that moment, so the human cannot end a session for a stop they did not see.
KillMatchesCurrentStop ==
    [][(Len(log') > Len(log) /\ log'[Len(log')].e = "kill") =>
        LET ev == log'[Len(log')]
            before == Derive(ev.s, log)
        IN before.st = "stopped" /\ before.lastStop = ev.res]_vars
=============================================================================
