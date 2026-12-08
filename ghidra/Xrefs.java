// Headless Ghidra script: list references to the given addresses (data or code).
// usage (analyzeHeadless ... -postScript Xrefs.java <outfile> <rva|name> ...)
//   prints one line per reference: target, from RVA, ref type, containing function (name + RVA).
// @category tfcoop
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.listing.Function;
import ghidra.program.model.symbol.Reference;
import ghidra.program.model.symbol.Symbol;
import java.io.PrintWriter;

public class Xrefs extends GhidraScript {
    @Override
    protected void run() throws Exception {
        String[] args = getScriptArgs();
        long base = currentProgram.getImageBase().getOffset();
        try (PrintWriter out = new PrintWriter(args[0], "UTF-8")) {
            for (int i = 1; i < args.length; i++) {
                Address a;
                Symbol s = getSymbol(args[i], null);
                if (s != null) a = s.getAddress();
                else a = toAddr(base + Long.parseUnsignedLong(args[i].replaceFirst("^0x", ""), 16));
                out.printf("== %s (RVA %X)%n", args[i], a.getOffset() - base);
                int n = 0;
                for (Reference r : getReferencesTo(a)) {
                    Address from = r.getFromAddress();
                    Function f = getFunctionContaining(from);
                    out.printf("  from %X %-14s in %s%s%n", from.getOffset() - base, r.getReferenceType(),
                        f == null ? "?" : f.getName(),
                        f == null ? "" : String.format(" (%X)", f.getEntryPoint().getOffset() - base));
                    n++;
                }
                if (n == 0) out.println("  (none)");
            }
        }
    }
}
