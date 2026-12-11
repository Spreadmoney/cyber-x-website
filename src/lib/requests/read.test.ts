import { describe, expect, it, vi } from "vitest";

const lookup = vi.hoisted(() => vi.fn());
vi.mock("./store", () => ({ readCodeLink: lookup }));
vi.mock("@/lib/db", () => ({ CantReachError: class CantReachError extends Error {} }));

import { CantReachError } from "@/lib/db";

import { readRequest } from "./read";

describe("reading a link for the page", () => {
  it("looks up a code of ours and shows who is asking", async () => {
    lookup.mockResolvedValue({ outcome: "open", ownerName: "Chidi Eze", ownerAlias: "chidi.eze" });
    expect(await readRequest("cx7k2b1509")).toEqual({
      view: {
        state: "open",
        code: "CX-7K2B-1509",
        from: { name: "Chidi Eze", alias: "chidi.eze" },
      },
    });
    expect(lookup).toHaveBeenCalledWith("CX-7K2B-1509");
  });

  it("never looks up what can't be a code of ours", async () => {
    lookup.mockClear();
    expect(await readRequest("../../etc")).toEqual({ view: { state: "not_real" } });
    expect(await readRequest("k7Q2mX9pLw")).toEqual({ view: { state: "not_real" } });
    expect(lookup).not.toHaveBeenCalled();
  });

  it("says when Cyber X can't be reached, rather than calling the link fake", async () => {
    lookup.mockRejectedValue(new CantReachError("down"));
    expect(await readRequest("CX-7K2B-1509")).toEqual({
      view: { state: "not_real" },
      cantReach: true,
    });
  });

  it("lets any other failure through", async () => {
    lookup.mockImplementation(async () => {
      throw new TypeError("else");
    });
    await expect(readRequest("CX-7K2B-1509")).rejects.toThrow("else");
  });
});
