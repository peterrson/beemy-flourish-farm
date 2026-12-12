// generate-types.mjs — parses schema.sql and emits database.types.ts
// Docker-free, network-free. Reads only the local schema.sql.
import fs from "node:fs";

const sql = fs.readFileSync("schema.sql", "utf8");

// Type mapping
const tmap = (sqltype) => {
  const t = sqltype.toLowerCase();
  if (t.startsWith("uuid")) return "string";
  if (t.startsWith("text") || t.startsWith("char") || t.startsWith("varchar")) return "string";
  if (t.startsWith("timestamp")) return "string";
  if (t.startsWith("date")) return "string";
  if (t.startsWith("time")) return "string";
  if (t.startsWith("numeric") || t.startsWith("decimal") || t.startsWith("real") || t.startsWith("double")) return "number";
  if (t.startsWith("int") || t.startsWith("bigint") || t.startsWith("smallint")) return "number";
  if (t.startsWith("boolean") || t === "bool") return "boolean";
  if (t.startsWith("json") || t.startsWith("jsonb")) return "Json";
  if (t.endsWith("[]")) return tmap(t.slice(0, -2)) + "[]";
  return "unknown";
};

// Parse CREATE TABLE blocks. pg_dump format is deterministic.
const tables = {};
const tableRe = /CREATE TABLE public\.(\w+) \(([\s\S]*?)\n\);/g;
let m;
while ((m = tableRe.exec(sql))) {
  const name = m[1];
  const body = m[2];
  const columns = {};
  for (const line of body.split("\n")) {
    const colRe = /^\s{4}(\w+)\s+([\w\s()\d,]+?)(?:\s+(?:DEFAULT|NOT NULL|GENERATED|CHECK|REFERENCES|COLLATE|,|$))/;
    const cm = line.match(colRe);
    if (!cm) continue;
    const [, col, rawType] = cm;
    if (["CONSTRAINT", "PRIMARY", "UNIQUE", "FOREIGN", "CHECK"].includes(col.toUpperCase())) continue;
    const nullable = !/NOT NULL/.test(line);
    columns[col] = { type: tmap(rawType.trim()), nullable };
  }
  tables[name] = columns;
}

// Parse functions. We only need their existence for the Functions section.
const functions = {};
const fnRe = /CREATE FUNCTION public\.(\w+)\(([^)]*)\)\s+RETURNS\s+([\s\S]*?)\s+(?:LANGUAGE|AS|SET|SECURITY)/g;
while ((m = fnRe.exec(sql))) {
  const [, fname, args, ret] = m;
  const argList = args
    .split(",")
    .map((a) => a.trim())
    .filter(Boolean)
    .map((a) => {
      const parts = a.split(/\s+/);
      const name = parts[0];
      const type = parts.slice(1).find((p) => !["DEFAULT", "NULL", "="].includes(p.toUpperCase())) || "text";
      const optional = /DEFAULT/i.test(a);
      return `${name}${optional ? "?" : ""}: ${tmap(type)}`;
    })
    .join("; ");
  const retType = /^(void|boolean|integer|numeric|text|uuid|record|TABLE)/i.test(ret.trim())
    ? ret.trim().split(/\s+/)[0]
    : "unknown";
  const tsRet =
    retType.toLowerCase() === "void" ? "undefined" :
    retType.toLowerCase() === "boolean" ? "boolean" :
    retType.toLowerCase() === "integer" || retType.toLowerCase() === "numeric" ? "number" :
    retType.toLowerCase() === "uuid" || retType.toLowerCase() === "text" ? "string" :
    retType.toUpperCase() === "TABLE" ? "unknown" :
    "unknown";
  functions[fname] = { Args: argList, Returns: tsRet };
}

// Emit
const tableEntries = Object.entries(tables).map(([name, cols]) => {
  const colLines = Object.entries(cols).map(([cn, { type, nullable }]) =>
    `        ${cn}: ${nullable ? `${type} | null` : type}`
  ).join("\n");
  return `      ${name}: {
      Row: {
${colLines}
      }
      Insert: {
${Object.entries(cols).map(([cn, { type }]) => `        ${cn}?: ${type}`).join("\n")}
      }
      Update: {
${Object.entries(cols).map(([cn, { type }]) => `        ${cn}?: ${type}`).join("\n")}
      }
    }`;
}).join("\n");

const fnEntries = Object.entries(functions).map(([name, { Args, Returns }]) =>
  `      ${name}: { Args: { ${Args} }, Returns: ${Returns} }`
).join("\n");

const out = `export type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[];

export type Database = {
  public: {
    Tables: {
${tableEntries}
    };
    Views: Record<string, never>;
    Functions: {
${fnEntries}
    };
    Enums: Record<string, never>;
    CompositeTypes: Record<string, never>;
  };
};
`;

fs.writeFileSync("src/types/database.types.ts", out, "utf8");
console.log(`Wrote src/types/database.types.ts`);
console.log(`Tables: ${Object.keys(tables).length}, Functions: ${Object.keys(functions).length}`);