// Headless Ghidra script: decompile the functions at the given addresses and write C to a file.
// usage (analyzeHeadless ... -postScript Decompile.java <outfile> <addr> [<addr> ...])
//   addresses are RVAs (hex, e.g. 18FDD0) or names already in the program (e.g. GhostLoop).
// @category tfcoop
import ghidra.app.decompiler.DecompInterface;
import ghidra.app.decompiler.DecompileResults;
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.listing.Function;
import ghidra.program.model.symbol.Symbol;
import java.io.PrintWriter;

public class Decompile extends GhidraScript {
    @Override
    protected void run() throws Exception {
        String[] args = getScriptArgs();
        if (args.length < 2) { println("usage: Decompile.java <outfile> <rva|name> ..."); return; }
        DecompInterface dec = new DecompInterface();
        dec.openProgram(currentProgram);
        long base = currentProgram.getImageBase().getOffset();
        try (PrintWriter out = new PrintWriter(args[0], "UTF-8")) {
            for (int i = 1; i < args.length; i++) {
                Address a = null;
                Symbol s = getSymbol(args[i], null);
                if (s != null) a = s.getAddress();
                else {
                    try { a = toAddr(base + Long.parseUnsignedLong(args[i].replaceFirst("^0x", ""), 16)); }
                    catch (NumberFormatException e) { out.println("// " + args[i] + ": not a name or hex RVA\n"); continue; }
                }
                Function f = getFunctionContaining(a);
                if (f == null) { disassemble(a); f = createFunction(a, null); }
                if (f == null) { out.println("// " + args[i] + ": no function at " + a + "\n"); continue; }
                long rva = f.getEntryPoint().getOffset() - base;
                DecompileResults r = dec.decompileFunction(f, 120, monitor);
                out.printf("// ===== %s  RVA %X  (asked: %s)%n", f.getName(), rva, args[i]);
                out.println(r.decompileCompleted() ? r.getDecompiledFunction().getC() : "// decompile failed: " + r.getErrorMessage());
                out.println();
            }
        }
        dec.dispose();
    }
}
