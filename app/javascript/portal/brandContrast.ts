export type ThemeRequest = { abi: 'v1' | 'v2'; color: string };

// Fixed module, no imports, linear memory, loops or indirect calls.
// (func (export "light") (param i32 i32 i32) (result i32)
//   (i32.ge_u (i32.add (i32.add (i32.mul (local.get 0) (i32.const 3))
//     (i32.mul (local.get 1) (i32.const 6))) (local.get 2)) (i32.const 1280)))
const code = new Uint8Array([
  0,97,115,109,1,0,0,0, 1,8,1,96,3,127,127,127,1,127,
  3,2,1,0, 7,9,1,5,108,105,103,104,116,0,0,
  10,22,1,20,0,32,0,65,3,108,32,1,65,6,108,106,32,2,106,65,128,10,79,11,
]);

export function contrast({ abi, color }: ThemeRequest): string {
  if (!['v1', 'v2'].includes(abi) || typeof color !== 'string' ||
    !/^#[A-Fa-f0-9]{6}$/.test(color)) throw new TypeError('Invalid theme');
  const instance = new WebAssembly.Instance(new WebAssembly.Module(code));
  const light = instance.exports.light as (r:number, g:number, b:number) => number;
  const rgb = Number.parseInt(color.slice(1),16);
  return light(rgb >>> 16, (rgb >>> 8) & 255, rgb & 255) ? '#000000' : '#ffffff';
}
