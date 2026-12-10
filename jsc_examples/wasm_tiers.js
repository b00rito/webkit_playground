// A hand-assembled WebAssembly module, called until it tiers up.
// (module (func (export "sum") (param i32) (result i32) (local i32)
//   block loop
//     local.get 0 i32.eqz br_if 1                 ;; while (n != 0)
//     local.get 1 local.get 0 i32.add local.set 1 ;;   acc += n
//     local.get 0 i32.const 1 i32.sub local.set 0 ;;   n -= 1
//     br 0
//   end end
//   local.get 1))
const bytes = new Uint8Array([
    // magic, version 1
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    // type section: (i32) -> i32
    0x01, 0x06, 0x01, 0x60, 0x01, 0x7f, 0x01, 0x7f,
    // function section: 1 function, type 0
    0x03, 0x02, 0x01, 0x00,
    // export section: "sum" = function 0
    0x07, 0x07, 0x01, 0x03, 0x73, 0x75, 0x6d, 0x00, 0x00,
    // code section: 1 body, 1 local i32
    0x0a, 0x23, 0x01, 0x21, 0x01, 0x01, 0x7f,
    0x02, 0x40, 0x03, 0x40,                    // block, loop
    0x20, 0x00, 0x45, 0x0d, 0x01,              // n == 0? leave the block
    0x20, 0x01, 0x20, 0x00, 0x6a, 0x21, 0x01,  // acc += n
    0x20, 0x00, 0x41, 0x01, 0x6b, 0x21, 0x00,  // n -= 1
    0x0c, 0x00, 0x0b, 0x0b,                    // br 0, end loop, end block
    0x20, 0x01, 0x0b,                          // local.get 1, end
]);
const module = new WebAssembly.Module(bytes);
const { sum } = new WebAssembly.Instance(module).exports;

print("sum(10) =", sum(10));

let total = 0;

for (let i = 0; i < 2000; i++) {
    total = (total + sum(1000)) | 0;
}

print("done, total =", total);

// EOF
