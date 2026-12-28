export default {
  collection: 'articles',
  fields: [{ name: 'title' }, { name: 'body', large: true }],
  label: item => item.title,
  action: {
    path: 'preview',
    request: query => ({ schema_version: 1, query }),
    summary(data, t) {
      if (!data.deflected) return t('CW_OP.AGENT');
      return [data.citations[0].title, data.answer_excerpt].join(' · ');
    },
  },
};
