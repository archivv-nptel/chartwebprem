import { frontendURL } from 'dashboard/helper/URLHelper';

export const routes = Array.from({ length: 16 }, (_, index) => {
  const batch = index + 1;
  return {
    path: frontendURL(`accounts/:accountId/chartwebprem/batch-${batch}`),
    name: `chartwebprem_batch${batch}_console`,
    meta: { permissions: ['administrator'] },
    component: () => import('./ConfigurationConsole.vue'),
    props: { batch },
  };
});
