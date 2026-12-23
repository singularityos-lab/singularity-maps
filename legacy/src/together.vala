namespace Singularity.Apps.Maps {

    public class PeerView {
        public string name;
        public double lat;
        public double lon;
        public Sit.RGBA color;
    }

    public class PlanTogether : Object {
        public const string KIND = "Map";

        public Singularity.Collab.Session session { get; private set; }
        public bool hosting { get; private set; }
        public bool read_only { get; private set; default = false; }
        private Singularity.Collab.Record record;
        private Singularity.Collab.Document places_part;
        private Singularity.Collab.Document route_part;
        private Gee.HashMap<string, PeerView> peers = new Gee.HashMap<string, PeerView> ();

        public signal void places_changed ();
        public signal void route_changed ();
        public signal void people_changed ();
        public signal void ended ();

        public PlanTogether (string title, bool hosting) {
            this.hosting = hosting;
            record = new Singularity.Collab.Record ();
            places_part = new Singularity.Collab.Document ();
            route_part = new Singularity.Collab.Document ();
            record.add ("places", places_part);
            record.add ("route", route_part);
            session = new Singularity.Collab.Session (KIND, title, record);
            places_part.changed.connect (() => places_changed ());
            route_part.changed.connect (() => route_changed ());
            record.presence.connect ((who, state) => {
                if (!state.has_member ("lat")) {
                    peers.unset (who);
                } else {
                    var peer = peers[who];
                    if (peer == null) {
                        peer = new PeerView ();
                        peer.name = who;
                        peer.color = Singularity.PresenceColors.rgba_for_id (who);
                        peers[who] = peer;
                    }
                    peer.lat = state.get_double_member_with_default ("lat", 0);
                    peer.lon = state.get_double_member_with_default ("lon", 0);
                }
                people_changed ();
            });
            session.person_joined.connect (() => people_changed ());
            session.person_left.connect ((name) => {
                peers.unset (name);
                people_changed ();
            });
            session.closed.connect (() => ended ());
        }

        public void join (string session_id, string snapshot, string role, string from) {
            read_only = role == "view";
            record.load (snapshot);
            session.join (session_id, from);
        }

        public async void stop () {
            yield session.stop ();
        }

        public void show_view (double lat, double lon, double zoom) {
            var p = new Json.Object ();
            p.set_double_member ("lat", lat);
            p.set_double_member ("lon", lon);
            p.set_double_member ("z", zoom);
            record.set_presence (p);
        }

        public Gee.Collection<PeerView> peer_views () {
            return peers.values;
        }

        public PeerView? peer (string name) {
            return peers[name];
        }

        public bool has_place (Place p) {
            return places_part.get (p.key ()) != null;
        }

        public void add_place (Place p, string by) {
            if (read_only) return;
            var o = p.to_json ().get_object ();
            o.set_string_member ("by", by);
            places_part.set (p.key (), Singularity.Collab.Shared.encode (o));
            places_changed ();
        }

        public void remove_place (Place p) {
            if (read_only) return;
            places_part.remove (p.key ());
            places_changed ();
        }

        public Gee.List<Place> places (out Gee.Map<string, string> added_by) {
            var list = new Gee.ArrayList<Place> ();
            var by = new Gee.HashMap<string, string> ();
            foreach (var e in places_part.values ().entries) {
                var o = Singularity.Collab.Shared.decode (e.value);
                if (o == null) continue;
                var p = Place.from_json (o);
                list.add (p);
                by[p.key ()] = o.get_string_member_with_default ("by", "");
            }
            list.sort ((a, b) => a.name.collate (b.name));
            added_by = by;
            return list;
        }

        public void set_route (Place? from, Place? to, Mode mode) {
            if (read_only) return;
            route_part.set ("from", from != null ? Singularity.Collab.Shared.encode (from.to_json ().get_object ()) : null);
            route_part.set ("to", to != null ? Singularity.Collab.Shared.encode (to.to_json ().get_object ()) : null);
            route_part.set ("mode", ((int) mode).to_string ());
        }

        public Place? route_place (string which) {
            string? text = route_part.get (which);
            if (text == null) return null;
            var o = Singularity.Collab.Shared.decode (text);
            return o != null ? Place.from_json (o) : null;
        }

        public Mode route_mode () {
            string? m = route_part.get ("mode");
            return m != null ? (Mode) int.parse (m) : Mode.CAR;
        }

        public bool has_route () {
            return route_part.get ("from") != null || route_part.get ("to") != null;
        }
    }
}
