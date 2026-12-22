import { frontendURL } from '../../../helper/URLHelper';
import Batch1Console from './Batch1Console.vue';
import Batch2Console from './Batch2Console.vue';
import Batch3Console from './Batch3Console.vue';
import Batch4Console from './Batch4Console.vue';
import Batch5Console from './Batch5Console.vue';
import Batch6Console from './Batch6Console.vue';
import Batch7Console from './Batch7Console.vue';
import Batch8Console from './Batch8Console.vue';
import Batch9Console from './Batch9Console.vue';
import Batch10Console from './Batch10Console.vue';
import Batch11Console from './Batch11Console.vue';
import Batch12Console from './Batch12Console.vue';
import Batch13Console from './Batch13Console.vue';
import Batch14Console from './Batch14Console.vue';
import Batch15Console from './Batch15Console.vue';
import Batch16Console from './Batch16Console.vue';

export const routes = [
  {
    path: frontendURL('accounts/:accountId/chartwebprem/batch-1'),
    name: 'chartwebprem_batch1_console',
    meta: { permissions: ['administrator', 'agent', 'custom_role'] },
    component: Batch1Console,
  },
  {
    path: frontendURL('accounts/:accountId/chartwebprem/batch-2'),
    name: 'chartwebprem_batch2_console',
    meta: { permissions: ['administrator', 'agent', 'custom_role'] },
    component: Batch2Console,
  },
  {
    path: frontendURL('accounts/:accountId/chartwebprem/batch-3'),
    name: 'chartwebprem_batch3_console',
    meta: { permissions: ['administrator', 'agent', 'custom_role'] },
    component: Batch3Console,
  },
  {
    path: frontendURL('accounts/:accountId/chartwebprem/batch-4'),
    name: 'chartwebprem_batch4_console',
    meta: { permissions: ['administrator', 'agent', 'custom_role'] },
    component: Batch4Console,
  },
  {
    path: frontendURL('accounts/:accountId/chartwebprem/batch-5'),
    name: 'chartwebprem_batch5_console',
    meta: { permissions: ['administrator', 'agent', 'custom_role'] },
    component: Batch5Console,
  },
  {
    path: frontendURL('accounts/:accountId/chartwebprem/batch-6'),
    name: 'chartwebprem_batch6_console',
    meta: { permissions: ['administrator', 'agent', 'custom_role'] },
    component: Batch6Console,
  },
  {
    path: frontendURL('accounts/:accountId/chartwebprem/batch-7'),
    name: 'chartwebprem_batch7_console',
    meta: { permissions: ['administrator', 'agent', 'custom_role'] },
    component: Batch7Console,
  },
  {
    path: frontendURL('accounts/:accountId/chartwebprem/batch-8'),
    name: 'chartwebprem_batch8_console',
    meta: { permissions: ['administrator', 'agent', 'custom_role'] },
    component: Batch8Console,
  },
  {
    path: frontendURL('accounts/:accountId/chartwebprem/batch-9'),
    name: 'chartwebprem_batch9_console',
    meta: { permissions: ['administrator', 'agent', 'custom_role'] },
    component: Batch9Console,
  },
  {
    path: frontendURL('accounts/:accountId/chartwebprem/batch-10'),
    name: 'chartwebprem_batch10_console',
    meta: { permissions: ['administrator', 'agent', 'custom_role'] },
    component: Batch10Console,
  },
  {
    path: frontendURL('accounts/:accountId/chartwebprem/batch-11'),
    name: 'chartwebprem_batch11_console',
    meta: { permissions: ['administrator', 'agent', 'custom_role'] },
    component: Batch11Console,
  },
  {
    path: frontendURL('accounts/:accountId/chartwebprem/batch-12'),
    name: 'chartwebprem_batch12_console',
    meta: { permissions: ['administrator', 'agent', 'custom_role'] },
    component: Batch12Console,
  },
  {
    path: frontendURL('accounts/:accountId/chartwebprem/batch-13'),
    name: 'chartwebprem_batch13_console',
    meta: { permissions: ['administrator', 'agent', 'custom_role'] },
    component: Batch13Console,
  },
  {
    path: frontendURL('accounts/:accountId/chartwebprem/batch-14'),
    name: 'chartwebprem_batch14_console',
    meta: { permissions: ['administrator', 'agent', 'custom_role'] },
    component: Batch14Console,
  },
  {
    path: frontendURL('accounts/:accountId/chartwebprem/batch-15'),
    name: 'chartwebprem_batch15_console',
    meta: { permissions: ['administrator', 'agent', 'custom_role'] },
    component: Batch15Console,
  },
  {
    path: frontendURL('accounts/:accountId/chartwebprem/batch-16'),
    name: 'chartwebprem_batch16_console',
    meta: { permissions: ['administrator', 'agent', 'custom_role'] },
    component: Batch16Console,
  },
];
