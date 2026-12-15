import { test } from "node:test";
import assert from "node:assert/strict";
import { shortLines } from "./stock-short";

const products = [
  { id: "a", name: "75cl Bottled Water", unit: "Pack" },
  { id: "b", name: "50cl Bottled Water", unit: "Pack" },
];
const stock = (id: string) => ({ a: 55, b: 300 })[id] ?? 0;

test("more than the stock is short; exactly the stock is not", () => {
  const r = shortLines(
    [
      { product_id: "a", quantity: 550 },
      { product_id: "b", quantity: 300 },
    ],
    products,
    stock,
  );
  assert.deepEqual(r, [{ id: "a", name: "75cl Bottled Water", unit: "Pack", have: 55, want: 550 }]);
});

test("two lines of one product share its stock", () => {
  const two = [
    { product_id: "a", quantity: 30 },
    { product_id: "a", quantity: 30 },
  ];
  assert.equal(shortLines(two, products, stock)[0].want, 60);
});

test("empty lines and unlisted products are ignored", () => {
  const r = shortLines(
    [
      { product_id: "", quantity: 9 },
      { product_id: "x", quantity: 9 },
    ],
    products,
    stock,
  );
  assert.deepEqual(r, []);
});
