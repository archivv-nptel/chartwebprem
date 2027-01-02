// Static keys are extracted into the dashboard bundle at compile time.
// ICU plural categories select a translated template before interpolation.
export const messages = {
  'en-US': { one: '{count} message', other: '{count} messages' },
  ar: {
    zero: 'لا رسائل',
    one: 'رسالة واحدة',
    two: 'رسالتان',
    few: '{count} رسائل',
    many: '{count} رسالة',
    other: '{count} رسالة',
  },
  he: { one: 'הודעה אחת', two: 'שתי הודעות', other: '{count} הודעות' },
  'bn-IN': { other: '{count}টি বার্তা' },
  'hi-IN': { one: '{count} संदेश', other: '{count} संदेश' },
  'fr-FR': { one: '{count} message', other: '{count} messages' },
};

export function messageCount(locale, count) {
  const language = Object.hasOwn(messages, locale) ? locale : 'en-US';
  const forms = messages[language];
  const category = new Intl.PluralRules(language).select(count);
  return (forms[category] || forms.other).replace(
    '{count}',
    new Intl.NumberFormat(language).format(count)
  );
}
