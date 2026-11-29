---- MODULE KeeperSlotAlternation ----
\* One free turn slot per Keeper, shared by two lines (RFC
\* a-keeper-takes-every-waiting-message-in-one-turn 4.1-3, #46120).
\*
\* The chat line's input is a claimable chat operation. The event line's input
\* is the request a heartbeat cycle leaves with the Owner; the cycle leaves one
\* at a time and waits for its turn. When the slot frees, the Owner looks first at
\* the line that did not take the last turn. That line takes the slot when it
\* has input; the other line takes it otherwise. A running turn is never ended
\* for the other line, so the model has no preemption.
\*
\* Input on either line can arrive at any step, without bound: a chat stream
\* that never runs dry is the case that starved the event line (#46120).
\*
\* Operator commands, maintenance, and restart also affect slot selection:
\* - Applied run-next or an interactive submit that actually interrupts a
\*   running turn gives the next turn to chat when chat is claimable.
\*   Interactive submit preserves the queue order.
\* - A maintenance run takes a free slot for an internal transaction. It
\*   belongs to neither line and does not change whose turn is next.
\* - The line that went last lives in Owner memory. A restart forgets it, and
\*   after a restart no line is owed a turn. The baseline Pick chooses chat
\*   on a tie. The properties cover alternation, operator choice and progress.
\* Operator commands, maintenance runs and restarts are bounded only so that a
\* fair run cannot be made of them alone.
\*
\* The model abstracts chat admission gates, parked offers withdrawing, and
\* starting a parked offer without event input. Restart retains event work
\* as waiting, representing a requester making the offer again.
\*
\* [lastLine] is what the implementation remembers. [prevTurn] is a ghost: the
\* line that really took the last turn in this Owner's life. The invariant is
\* stated against the ghost, so a bug that corrupts [lastLine] is caught.
\*
\* An event turn that admits no row still counts as the event line's turn; its
\* rows stay in the queue and the next heartbeat cycle requests again, so the
\* line has input again afterwards.

EXTENDS TLC, Naturals

CONSTANTS
    MaxOperator,
    MaxMaintenance,
    MaxRestarts

ASSUME Bounds ==
    /\ MaxOperator \in Nat
    /\ MaxMaintenance \in Nat
    /\ MaxRestarts \in Nat

Lines == {"chat", "event"}
NoLine == "none"
SlotStates == {"free", "chat", "event", "maintenance"}

NoStart == [ line |-> NoLine, prevTurn |-> NoLine, prevLast |-> NoLine,
             otherWaiting |-> FALSE, operatorPending |-> FALSE ]

VARIABLES
    slot,           \* who holds the slot
    lastLine,       \* Owner memory: the line the last turn went to
    prevTurn,       \* ghost: the line that took the last turn since the last restart
    operatorNext,   \* the operator directed the next turn to chat
    chatWaiting,    \* a chat operation is claimable
    eventWaiting,   \* the event line has input
    operatorCount,
    maintenanceCount,
    restarts,
    started         \* the most recent turn start, for the invariant

vars == << slot, lastLine, prevTurn, operatorNext, chatWaiting, eventWaiting,
           operatorCount, maintenanceCount, restarts, started >>

TypeOK ==
    /\ slot \in SlotStates
    /\ lastLine \in Lines \cup {NoLine}
    /\ prevTurn \in Lines \cup {NoLine}
    /\ operatorNext \in BOOLEAN
    /\ chatWaiting \in BOOLEAN
    /\ eventWaiting \in BOOLEAN
    /\ operatorCount \in 0..MaxOperator
    /\ maintenanceCount \in 0..MaxMaintenance
    /\ restarts \in 0..MaxRestarts
    /\ started \in [ line : Lines \cup {NoLine}
                   , prevTurn : Lines \cup {NoLine}
                   , prevLast : Lines \cup {NoLine}
                   , otherWaiting : BOOLEAN
                   , operatorPending : BOOLEAN ]

\* The same line takes two turns in a row only when the other line had nothing
\* to start at the second choice, or the operator directed this turn to chat.
Alternation ==
    started.line = started.prevTurn
        => (~started.otherWaiting \/ (started.operatorPending /\ started.line = "chat"))

OperatorGetsNext == started.operatorPending => started.line = "chat"

\* Progress (RFC §8): input on a line is eventually started.
EventProgress == eventWaiting ~> (slot = "event")
ChatProgress == chatWaiting ~> (slot = "chat")

Init ==
    /\ slot = "free"
    /\ lastLine = NoLine
    /\ prevTurn = NoLine
    /\ operatorNext = FALSE
    /\ chatWaiting = FALSE
    /\ eventWaiting = FALSE
    /\ operatorCount = 0
    /\ maintenanceCount = 0
    /\ restarts = 0
    /\ started = NoStart

ChatArrives ==
    /\ ~chatWaiting
    /\ chatWaiting' = TRUE
    /\ UNCHANGED << slot, lastLine, prevTurn, operatorNext, eventWaiting,
                    operatorCount, maintenanceCount, restarts, started >>

EventArrives ==
    /\ ~eventWaiting
    /\ eventWaiting' = TRUE
    /\ UNCHANGED << slot, lastLine, prevTurn, operatorNext, chatWaiting,
                    operatorCount, maintenanceCount, restarts, started >>

\* Applied run-next or an interactive submit that actually interrupted a
\* running turn sets the chat preference. The model abstracts the interruption
\* and checks the next slot selection when chat is claimable.
OperatorNamesNext ==
    /\ chatWaiting
    /\ ~operatorNext
    /\ operatorCount < MaxOperator
    /\ operatorCount' = operatorCount + 1
    /\ operatorNext' = TRUE
    /\ UNCHANGED << slot, lastLine, prevTurn, chatWaiting, eventWaiting,
                    maintenanceCount, restarts, started >>

\* The Owner's choice for a free slot.
Pick ==
    IF operatorNext /\ chatWaiting THEN "chat"
    ELSE IF chatWaiting /\ eventWaiting
        THEN (IF lastLine = "chat" THEN "event" ELSE "chat")
    ELSE IF chatWaiting THEN "chat"
    ELSE IF eventWaiting THEN "event"
    ELSE NoLine

\* A started chat turn claims what was waiting; more may remain or arrive.
\* A started event turn takes what its line had; a turn that admits nothing
\* leaves its rows, which [EndEventTurnAdmittingNone] puts back.
StartTurnAs(line) ==
    /\ slot = "free"
    /\ slot' = line
    /\ lastLine' = line
    /\ prevTurn' = line
    /\ started' = [ line |-> line
                  , prevTurn |-> prevTurn
                  , prevLast |-> lastLine
                  , otherWaiting |-> IF line = "chat" THEN eventWaiting
                                     ELSE chatWaiting
                  , operatorPending |-> operatorNext /\ chatWaiting ]
    /\ IF line = "chat"
       THEN /\ chatWaiting' \in BOOLEAN
            /\ UNCHANGED eventWaiting
       ELSE /\ eventWaiting' = FALSE
            /\ UNCHANGED chatWaiting
    /\ operatorNext' = IF line = "chat" THEN FALSE ELSE operatorNext
    /\ UNCHANGED << operatorCount, maintenanceCount, restarts >>

StartTurn ==
    /\ Pick # NoLine
    /\ StartTurnAs(Pick)

EndChatTurn ==
    /\ slot = "chat"
    /\ slot' = "free"
    /\ UNCHANGED << lastLine, prevTurn, operatorNext, chatWaiting, eventWaiting,
                    operatorCount, maintenanceCount, restarts, started >>

EndEventTurnAdmitting ==
    /\ slot = "event"
    /\ slot' = "free"
    /\ UNCHANGED << lastLine, prevTurn, operatorNext, chatWaiting, eventWaiting,
                    operatorCount, maintenanceCount, restarts, started >>

\* The turn admitted no row: its rows are still ready, and the turn still
\* counts as the event line's.
EndEventTurnAdmittingNone ==
    /\ slot = "event"
    /\ slot' = "free"
    /\ eventWaiting' = TRUE
    /\ UNCHANGED << lastLine, prevTurn, operatorNext, chatWaiting,
                    operatorCount, maintenanceCount, restarts, started >>

EndTurn ==
    \/ EndChatTurn
    \/ EndEventTurnAdmitting
    \/ EndEventTurnAdmittingNone

MaintenanceStarts ==
    /\ slot = "free"
    /\ maintenanceCount < MaxMaintenance
    /\ maintenanceCount' = maintenanceCount + 1
    /\ slot' = "maintenance"
    /\ UNCHANGED << lastLine, prevTurn, operatorNext, chatWaiting, eventWaiting,
                    operatorCount, restarts, started >>

MaintenanceEnds ==
    /\ slot = "maintenance"
    /\ slot' = "free"
    /\ UNCHANGED << lastLine, prevTurn, operatorNext, chatWaiting, eventWaiting,
                    operatorCount, maintenanceCount, restarts, started >>

\* A process restart. A running turn ends with the process; durable inputs
\* stay. Owner memory, and with it the ghost history, starts empty.
Restart ==
    /\ restarts < MaxRestarts
    /\ restarts' = restarts + 1
    /\ slot' = "free"
    /\ lastLine' = NoLine
    /\ prevTurn' = NoLine
    /\ operatorNext' = FALSE
    /\ started' = NoStart
    /\ UNCHANGED << chatWaiting, eventWaiting, operatorCount, maintenanceCount >>

Next ==
    \/ ChatArrives
    \/ EventArrives
    \/ OperatorNamesNext
    \/ StartTurn
    \/ EndTurn
    \/ MaintenanceStarts
    \/ MaintenanceEnds
    \/ Restart

\* A free slot with input is taken, a running turn ends, and a maintenance run
\* ends (RFC §5: provider and store are eventually usable).
Fairness ==
    /\ WF_vars(StartTurn)
    /\ WF_vars(EndTurn)
    /\ WF_vars(MaintenanceEnds)

Spec == Init /\ [][Next]_vars /\ Fairness

\* ---------------------------------------------------------------------------
\* Bug models. Each must violate its configured safety or progress property.

\* Ignore operator priority when ordinary alternation would select the event.
EventStartsDespiteOperator ==
    /\ operatorNext /\ chatWaiting /\ eventWaiting /\ lastLine = "chat"
    /\ StartTurnAs("event")

SpecOperatorIgnored ==
    Init /\ [][Next \/ EventStartsDespiteOperator]_vars /\ Fairness

\* main before #46120: a free slot goes to claimable chat first, whatever went
\* last. The event line is offered only what chat leaves.
ChatFirstStart ==
    /\ chatWaiting
    /\ StartTurnAs("chat")

SpecChatFirst == Init /\ [][Next \/ ChatFirstStart]_vars /\ Fairness

\* A maintenance run that forgets whose turn is next.
MaintenanceEndsClearingLastLine ==
    /\ slot = "maintenance"
    /\ slot' = "free"
    /\ lastLine' = NoLine
    /\ UNCHANGED << prevTurn, operatorNext, chatWaiting, eventWaiting,
                    operatorCount, maintenanceCount, restarts, started >>

SpecMaintenanceClears ==
    Init /\ [][Next \/ MaintenanceEndsClearingLastLine]_vars /\ Fairness

\* An event turn that admitted no row does not count: the line the Owner
\* remembers goes back to what it was before the turn started.
EndEventTurnAdmittingNoneUncounted ==
    /\ slot = "event"
    /\ slot' = "free"
    /\ eventWaiting' = TRUE
    /\ lastLine' = started.prevLast
    /\ UNCHANGED << prevTurn, operatorNext, chatWaiting,
                    operatorCount, maintenanceCount, restarts, started >>

SpecZeroAdmitUncounted ==
    Init /\ [][Next \/ EndEventTurnAdmittingNoneUncounted]_vars /\ Fairness

====
