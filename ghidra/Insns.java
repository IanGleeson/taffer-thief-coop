// Headless Ghidra script: the first instructions of the given functions/addresses, with their bytes.
// usage (analyzeHeadless ... -postScript Insns.java <outfile> <count> <rva|name> ...)
//   prints "RVA  bytes  mnemonic operands" for <count> instructions from each address (for detours:
//   which whole instructions fit in the first 5..15 bytes, and whether any is rip-relative).
// @category tfcoop
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.listing.Instruction;
import ghidra.program.model.symbol.Symbol;
import java.io.PrintWriter;

public class Insns extends GhidraScript {
    @Override
    protected void run() throws Exception {
        String[] args = getScriptArgs();
        long base = currentProgram.getImageBase().getOffset();
        int count = Integer.parseInt(args[1]);
        try (PrintWriter out = new PrintWriter(args[0], "UTF-8")) {
            for (int i = 2; i < args.length; i++) {
                Address a;
                Symbol s = getSymbol(args[i], null);
                if (s != null) a = s.getAddress();
                else a = toAddr(base + Long.parseUnsignedLong(args[i].replaceFirst("^0x", ""), 16));
                out.printf("== %s (RVA %X)%n", args[i], a.getOffset() - base);
                Instruction ins = getInstructionAt(a);
                for (int k = 0; k < count && ins != null; k++) {
                    StringBuilder hex = new StringBuilder();
                    for (byte b : ins.getBytes()) hex.append(String.format("%02X ", b & 0xFF));
                    out.printf("  %X  %-30s %s%n", ins.getAddress().getOffset() - base, hex.toString().trim(), ins.toString());
                    ins = ins.getNext();
                }
            }
        }
    }
}
