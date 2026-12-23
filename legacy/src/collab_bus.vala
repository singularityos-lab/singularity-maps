namespace Singularity.Apps.Maps {

    [DBus (name = "dev.sinty.Collab.Map1")]
    public class MapCollabBus : Object {
        private unowned MapsApp app;

        public MapCollabBus (MapsApp app) {
            this.app = app;
        }

        public void receive (string title, string payload, string from) throws Error {
            var o = Singularity.Collab.Shared.decode (payload);
            if (o == null) throw new IOError.INVALID_DATA ("not a place");
            app.show_place (Place.from_json (o));
        }

        public void join (string session, string title, string snapshot, string role, string from) throws Error {
            app.join_together (session, title, snapshot, role, from);
        }
    }
}
