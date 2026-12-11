// Deprecated name, kept so callers of "app_process / Prov" (and prov.dex) keep working: use QrProvisioner.
public class Prov {
    public static void main(String[] args) throws Exception {
        QrProvisioner.main(args);
    }
}
