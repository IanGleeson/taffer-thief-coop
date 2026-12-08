// Headless Ghidra script: apply names (and optional comments) from a text file to the program.
// File format, one per line:  <RVA hex> <kind> <name> [comment...]
//   kind = f (function: create if missing, rename) or d (data label)
//   lines starting with # are ignored.
// usage (analyzeHeadless ... -postScript ApplyNames.java <names.txt>)
// @category tfcoop
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.listing.CodeUnit;
import ghidra.program.model.listing.Function;
import ghidra.program.model.symbol.SourceType;
import java.nio.file.Files;
import java.nio.file.Paths;

public class ApplyNames extends GhidraScript {
    @Override
    protected void run() throws Exception {
        String[] args = getScriptArgs();
        long base = currentProgram.getImageBase().getOffset();
        int n = 0;
        for (String line : Files.readAllLines(Paths.get(args[0]))) {
            line = line.trim();
            if (line.isEmpty() || line.startsWith("#")) continue;
            String[] p = line.split("\\s+", 4);
            if (p.length < 3) continue;
            Address a = toAddr(base + Long.parseUnsignedLong(p[0], 16));
            if (p[1].equals("f")) {
                Function f = getFunctionAt(a);
                if (f == null) { disassemble(a); f = createFunction(a, p[2]); }
                if (f != null) f.setName(p[2], SourceType.USER_DEFINED);
            } else {
                createLabel(a, p[2], true, SourceType.USER_DEFINED);
            }
            if (p.length == 4) setPlateComment(a, p[3]);
            n++;
        }
        println("ApplyNames: " + n + " names applied");
    }
}
