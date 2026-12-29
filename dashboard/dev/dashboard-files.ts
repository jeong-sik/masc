// Vite resolves entries relative to dashboard/. The handbook reads the same public
// example patches in the dev server and in Vitest as in the production bundle.
export const dashboardFiles = { allow: ['.', '../docs/examples/patches'] }
