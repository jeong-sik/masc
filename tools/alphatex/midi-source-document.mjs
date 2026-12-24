import { validateMidiSource } from './midi-source.mjs'
import { validateSound } from './project-sound.mjs'

// A MIDI source read from or kept in a document can hold its own sound, as a
// phrase does. Note edits do not change the sound, so only the document is checked.
export function validateSourceDocument(document) {
  validateMidiSource(document)
  if (document.sound !== undefined) validateSound(document.sound)
  return document
}
