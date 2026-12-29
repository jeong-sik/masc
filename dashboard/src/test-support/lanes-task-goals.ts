/** Execution query reply for a picture with assigned work both on and off the roster. */
export function assignedGoalTasks(assignments: Readonly<Record<string, string>>) {
  const currentTasks = Object.entries(assignments).map(([goalId, assigneeName]) => ({
    id: btoa('Task:task-' + goalId), taskId: 'task-' + goalId, title: goalId,
    description: '', priority: 2, createdAt: '', lastTransitionAt: '', goalId,
    lifecycle: { __typename: 'TaskInProgress', assigneeName },
    contract: null, unansweredRejection: null, flawRejections: [], handoff: null,
  }))
  return { data: { tasks: {
    __typename: 'TasksSnapshot', currentTasks,
    backlog: { todo: 0, claimed: 0, inProgress: currentTasks.length, awaitingVerification: 0, done: 0, cancelled: 0 },
  } } }
}
