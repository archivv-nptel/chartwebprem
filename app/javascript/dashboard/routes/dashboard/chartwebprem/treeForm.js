function check(condition) {
  if (!condition) throw new Error('Invalid decision tree');
}
function text(value, limit) {
  check(typeof value === 'string' && value.trim().length > 0);
  check(
    !value.includes('\u0000') && new TextEncoder().encode(value).length <= limit
  );
  return value;
}

export function encodeTree(form) {
  const nodes = new Map(form.nodes.map(node => [node.id, node]));
  check(nodes.size === form.nodes.length && nodes.size <= 64);
  const visited = new Set();
  const active = new Set();
  const steps = new Map();
  function visit(id) {
    check(nodes.has(id) && !active.has(id));
    if (visited.has(id)) return;
    check(/^[a-z][a-z0-9_-]{0,39}$/.test(id));
    const node = nodes.get(id);
    const step = { text: text(node.text, 500) };
    active.add(id);
    if (node.kind === 'question') {
      const pairs = node.edges.map(edge => [text(edge.label, 80), edge.target]);
      check(pairs.length >= 1 && pairs.length <= 8);
      check(new Map(pairs).size === pairs.length);
      step.choices = Object.fromEntries(pairs);
      pairs.forEach(([, target]) => visit(target));
    } else {
      check(['solved', 'agent'].includes(node.kind));
      step.outcome = node.kind;
    }
    steps.set(id, step);
    active.delete(id);
    visited.add(id);
  }
  visit(form.start);
  check(visited.size === nodes.size && typeof form.publish === 'boolean');
  return {
    publish: form.publish,
    start: form.start,
    steps: Object.fromEntries(
      form.nodes.map(node => [node.id, steps.get(node.id)])
    ),
  };
}

export function decodeTree(raw) {
  if (!raw.trim()) {
    return {
      publish: false,
      start: 'first',
      nodes: [{ id: 'first', text: '', kind: 'question', edges: [] }],
    };
  }
  const data = JSON.parse(raw);
  check(Object.keys(data).sort().join() === 'publish,start,steps');
  const nodes = Object.entries(data.steps).map(([id, node]) => {
    check(
      Object.keys(node).sort().join() ===
        (node.choices ? 'choices,text' : 'outcome,text')
    );
    check(!Array.isArray(node.choices));
    return {
      id,
      text: node.text,
      kind: node.outcome ?? 'question',
      edges: Object.entries(node.choices ?? {}).map(([label, target]) => ({
        label,
        target,
      })),
    };
  });
  const form = { start: data.start, publish: data.publish, nodes };
  encodeTree(form);
  return form;
}
