import { signal } from '@preact/signals-react'

// Invalidates file read/write bases after an external write receipt or an
// unanswered write. A generation change alone does not prove a file commit.
// The request that receives a write receipt announces it (see
// receiveRuntimeTomlCommit), so a screen that stopped waiting cannot drop it;
// the code that handles an unanswered write announces its uncertainty.
export const runtimeTomlSourceGeneration = signal(0)

export function announceRuntimeTomlWritten(): void {
  runtimeTomlSourceGeneration.value += 1
}

export function announceRuntimeTomlWriteUncertain(): void {
  runtimeTomlSourceGeneration.value += 1
}
