import { createApp } from 'vue';
import { createI18n } from 'vue-i18n';
import ImportContacts from 'dashboard/routes/dashboard/chartwebprem/operations/R21-F19.vue';
import en from 'dashboard/i18n/locale/en/onboardingImport.json';
import '../dashboard/routes/dashboard/chartwebprem/contactImports.css';

const root = document.getElementById('contact-imports');
const app = createApp(ImportContacts, { accountId: root.dataset.account });
app.use(createI18n({ legacy: false, locale: 'en', messages: { en } }));
app.mount(root);
