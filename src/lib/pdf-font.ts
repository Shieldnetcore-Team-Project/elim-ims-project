// Every PDF the app makes -- statements, invoices, receipts, reports -- prints
// in Times (user, 2026-12-04: "use times new roman for fonts on all
// statements, prints and invoices"). jsPDF's built-in "times" is Times Roman,
// the same face as Times New Roman (Microsoft's own file can't be shipped).
//
// Imported once by each module that creates a jsPDF; on every new document:
//   * Helvetica (jsPDF's and autoTable's default) and Courier are drawn as
//     Times. The browser-printed roll receipts use Times New Roman itself.
//   * The Naira sign, which no built-in PDF font has, is written "N" -- it
//     printed as a broken "¦" and threw column widths out (2026-12-04).
import { jsPDF } from "jspdf";

const FONT_MAP: Record<string, string> = { helvetica: "times", arial: "times", courier: "times" };

const plain = (t: unknown): unknown =>
  typeof t === "string"
    ? t.replace(/₦/g, "N")
    : Array.isArray(t)
      ? t.map((x) => (typeof x === "string" ? x.replace(/₦/g, "N") : x))
      : t;

type Fn = (...args: unknown[]) => unknown;
type Doc = Record<string, Fn>;

const api = jsPDF.API as unknown as { events: [string, (this: Doc) => void][]; __timesHook?: true };

if (!api.__timesHook) {
  api.__timesHook = true;
  api.events.push([
    "initialized",
    function (this: Doc) {
      const wrap = (name: string, map: (args: unknown[]) => unknown[]) => {
        const orig = this[name];
        if (typeof orig !== "function") return;
        this[name] = (...args: unknown[]) => orig.apply(this, map(args));
      };
      wrap("setFont", ([font, ...rest]) => [
        typeof font === "string" ? (FONT_MAP[font.toLowerCase()] ?? font) : font,
        ...rest,
      ]);
      // Drawn and measured alike, so tables size their columns right.
      wrap("text", ([t, ...rest]) => [plain(t), ...rest]);
      wrap("getTextWidth", ([t, ...rest]) => [plain(t), ...rest]);
      wrap("getStringUnitWidth", ([t, ...rest]) => [plain(t), ...rest]);
      wrap("splitTextToSize", ([t, ...rest]) => [plain(t), ...rest]);
      this.setFont("times", "normal");
    },
  ]);
}

export {};
