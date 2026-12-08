// Headless Ghidra script: dump the vftable(s) of the given classes (RTTI names, e.g. cAISenses).
// usage (analyzeHeadless ... -postScript VTable.java <outfile> <class> ...)
//   prints slot, byte offset, target RVA and function name for each slot (stops at the first non-code pointer).
// @category tfcoop
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.listing.Function;
import ghidra.program.model.symbol.Symbol;
import ghidra.program.model.symbol.SymbolIterator;
import java.io.PrintWriter;

public class VTable extends GhidraScript {
    @Override
    protected void run() throws Exception {
        String[] args = getScriptArgs();
        long base = currentProgram.getImageBase().getOffset();
        try (PrintWriter out = new PrintWriter(args[0], "UTF-8")) {
            for (int i = 1; i < args.length; i++) {
                SymbolIterator it = currentProgram.getSymbolTable().getSymbols("vftable");
                boolean any = false;
                while (it.hasNext()) {
                    Symbol s = it.next();
                    String ns = s.getParentNamespace().getName(true);
                    if (!ns.equals(args[i]) && !ns.endsWith("::" + args[i])) continue;
                    any = true;
                    Address a = s.getAddress();
                    out.printf("== %s::vftable at %X%n", ns, a.getOffset() - base);
                    for (int k = 0; k < 120; k++) {
                        long p = getLong(a.add(8L * k));
                        Address t = toAddr(p);
                        Function f = getFunctionAt(t);
                        if (f == null && (getMemoryBlock(t) == null || !getMemoryBlock(t).isExecute())) break;
                        out.printf("  %3d +%03X %X %s%n", k, 8 * k, p - base, f == null ? "?" : f.getName());
                    }
                }
                if (!any) out.println("== " + args[i] + ": no vftable symbol");
            }
        }
    }
}
