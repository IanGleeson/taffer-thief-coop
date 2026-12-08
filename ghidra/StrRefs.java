// Headless Ghidra script: find defined strings containing each substring, list the functions that use them.
// usage (analyzeHeadless ... -postScript StrRefs.java <outfile> <substring> ...)
// @category tfcoop
import ghidra.app.script.GhidraScript;
import ghidra.program.model.listing.Data;
import ghidra.program.model.listing.DataIterator;
import ghidra.program.model.listing.Function;
import ghidra.program.model.symbol.Reference;
import java.io.PrintWriter;

public class StrRefs extends GhidraScript {
    @Override
    protected void run() throws Exception {
        String[] args = getScriptArgs();
        long base = currentProgram.getImageBase().getOffset();
        try (PrintWriter out = new PrintWriter(args[0], "UTF-8")) {
            DataIterator it = currentProgram.getListing().getDefinedData(true);
            while (it.hasNext() && !monitor.isCancelled()) {
                Data d = it.next();
                if (!d.hasStringValue()) continue;
                String v = String.valueOf(d.getValue());
                for (int i = 1; i < args.length; i++) {
                    if (!v.contains(args[i])) continue;
                    out.printf("== \"%s\" at %X%n", v.length() > 120 ? v.substring(0, 120) : v, d.getAddress().getOffset() - base);
                    for (Reference r : getReferencesTo(d.getAddress())) {
                        Function f = getFunctionContaining(r.getFromAddress());
                        out.printf("  from %X in %s%s%n", r.getFromAddress().getOffset() - base,
                            f == null ? "?" : f.getName(), f == null ? "" : String.format(" (%X)", f.getEntryPoint().getOffset() - base));
                    }
                }
            }
        }
    }
}
