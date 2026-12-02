import { expect, test } from "bun:test";
import { isCategory, isIndexable } from "./site";

test("indexable only on the prod stage and a canonical host", () => {
  expect(isIndexable("prod", "example.com")).toBe(true);
  expect(isIndexable("prod", "WWW.Example.com")).toBe(true);
  expect(isIndexable("prod", "tanstack-app-prod.spike2-prod.workers.dev")).toBe(false);
  expect(isIndexable("prod", "example.com.evil.test")).toBe(false);
  expect(isIndexable("pr-1", "example.com")).toBe(false);
  expect(isIndexable("local", "127.0.0.1")).toBe(false);
  expect(isIndexable(undefined, "example.com")).toBe(false);
});

test("categories are the fixed four", () => {
  expect(["general", "cosmetic", "orthodontics", "implants"].every(isCategory)).toBe(true);
  expect(isCategory("unknown")).toBe(false);
  expect(isCategory("General")).toBe(false);
});
