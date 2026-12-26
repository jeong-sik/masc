// Before their first thumbnails exist, import these drawings without the picker.
export const LOOKS = {
  quiet: { load: () => import('../src/flow-views/quiet/index') },
  dusk: { load: () => import('../src/flow-views/dusk/index') },
  najeon: { load: () => import('../src/flow-views/najeon/index') },
}
