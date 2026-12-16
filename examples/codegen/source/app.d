import vibe.odata;
import std.file : readText, write;
import std.stdio : stderr;
int main(string[] args) {
    if (args.length != 3) {
        stderr.writeln("Usage: odata-codegen metadata.xml output.d");
        return 2;
    }
    auto model = parseCsdl(readText(args[1]));
    write(args[2], generateDlang(model));
    return 0;
}
