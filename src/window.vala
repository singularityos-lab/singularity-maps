using Gtk;
using Singularity.Widgets;

namespace Singularity.Apps.Maps {

    public class MapsWindow : Singularity.Widgets.Window {
        private MapsApp app;
        private MapView map;
        private Overlay overlay;
        private Box panel;
        private Revealer panel_reveal;
        private SearchBubble search;
        private Label attribution;
        private Favorites favorites;
        private Button fav_bubble;
        private Button layers_bubble;
        private Button locate_bubble;
        private Place? origin;
        private Place? destination;
        private Mode mode = Mode.CAR;
        private Route? route;
        private int search_serial;
        private double located_lat = double.NAN;
        private double located_lon = double.NAN;
        private KeyFile state = new KeyFile ();
        private string state_path;
        private string panel_kind = "";
        private string panel_query = "";
        private string panel_message = "";
        private Gee.List<Place> results = new Gee.ArrayList<Place> ();
        private PlanTogether? together = null;
        private PlanTogether? together_pending = null;
        private bool together_view_only = false;
        private Button together_bubble;
        private bool applying_route = false;
        private uint view_timeout = 0;

        public MapsWindow (MapsApp app) {
            Object (application: app);
            this.app = app;
            set_default_size (1180, 800);
            set_title (_("Maps"));
            favorites = app.favorites;
            state_path = Path.build_filename (Environment.get_user_config_dir (), "singularity", "maps.ini");
            var sources = TileSource.all ();
            string layer = "osm";
            try {
                state.load_from_file (state_path, KeyFileFlags.NONE);
                layer = state.get_string ("View", "layer");
            } catch (Error e) {
            }
            TileSource source = sources[0];
            foreach (var s in sources) if (s.id == layer) source = s;
            map = new MapView (source);
            map.hexpand = true;
            map.vexpand = true;
            try {
                map.set_center (state.get_double ("View", "lat"), state.get_double ("View", "lon"), state.get_double ("View", "zoom"));
            } catch (Error e) {
                map.set_center (45.4642, 9.19, 5);
            }
            overlay = new Overlay ();
            overlay.child = map;
            overlay.add_css_class ("maps-overlay");

            panel = new Box (Orientation.VERTICAL, 10);
            panel.add_css_class ("maps-panel-body");
            var panel_scroll = new ScrolledWindow ();
            panel_scroll.hscrollbar_policy = PolicyType.NEVER;
            panel_scroll.propagate_natural_height = true;
            panel_scroll.max_content_height = 560;
            panel_scroll.add_css_class ("maps-panel-scroll");
            panel_scroll.child = panel;
            var card = new Box (Orientation.VERTICAL, 0);
            card.add_css_class ("maps-panel");
            card.overflow = Overflow.HIDDEN;
            card.append (panel_scroll);
            var shadow_room = new Box (Orientation.VERTICAL, 0);
            shadow_room.add_css_class ("maps-panel-room");
            shadow_room.append (card);
            panel_reveal = new Revealer ();
            panel_reveal.transition_type = RevealerTransitionType.CROSSFADE;
            panel_reveal.child = shadow_room;
            panel_reveal.halign = Align.START;
            panel_reveal.valign = Align.START;
            panel_reveal.margin_start = 4;
            Singularity.Widgets.apply_titlebar_inset (panel_reveal);
            panel_reveal.set_size_request (380, -1);
            overlay.add_overlay (panel_reveal);

            var zoom_box = new Box (Orientation.VERTICAL, 8);
            zoom_box.add_css_class ("maps-zoom");
            zoom_box.halign = Align.END;
            zoom_box.valign = Align.END;
            zoom_box.margin_end = 14;
            zoom_box.margin_bottom = 40;
            var zin = new Button.from_icon_name ("zoom-in-symbolic");
            zin.add_css_class ("singularity-hover-btn");
            zin.tooltip_text = _("Zoom In");
            zin.clicked.connect (() => map.zoom_in ());
            var zout = new Button.from_icon_name ("zoom-out-symbolic");
            zout.add_css_class ("singularity-hover-btn");
            zout.tooltip_text = _("Zoom Out");
            zout.clicked.connect (() => map.zoom_out ());
            zoom_box.append (zin);
            zoom_box.append (zout);
            overlay.add_overlay (zoom_box);

            attribution = new Label ("");
            attribution.add_css_class ("maps-attribution");
            attribution.halign = Align.END;
            attribution.valign = Align.END;
            attribution.use_markup = true;
            attribution.activate_link.connect ((uri) => {
                new UriLauncher (uri).launch.begin (this, null);
                return true;
            });
            overlay.add_overlay (attribution);
            update_attribution ();
            set_content (overlay);

            search = add_bubble_search (_("Search for a Place"), (t) => { });
            search.entry.activate.connect (() => run_search (search.text));
            search.entry.search_changed.connect (() => {
                if (search.text.strip ().length >= 3) run_search (search.text, true);
                else if (search.text.strip () == "") hide_panel ();
            });
            locate_bubble = add_bubble_icon ("find-location-symbolic", _("Show My Location"), () => locate ());
            add_bubble_icon ("maps-directions-symbolic", _("Directions"), () => open_route (null, null));
            fav_bubble = add_bubble_icon ("starred-symbolic", _("Favorite Places"), () => show_favorites ());
            layers_bubble = add_bubble_icon ("maps-layers-symbolic", _("Map Type"), () => show_layers ());
            together_bubble = add_bubble_icon ("system-users-symbolic", _("Plan Together"), () => show_together_menu ());
            install_actions ();

            map.point_selected.connect ((lat, lon, x, y) => what_is_here (lat, lon));
            map.marker_selected.connect ((p) => show_place (p, false));
            map.moved.connect (schedule_save);
            map.moved.connect (schedule_view);
            close_request.connect (() => {
                save_state ();
                return false;
            });
            var keys = new EventControllerKey ();
            keys.key_pressed.connect ((keyval, code, st) => {
                bool ctrl = (st & Gdk.ModifierType.CONTROL_MASK) != 0;
                if (ctrl && keyval == Gdk.Key.f) {
                    search.grab_focus_entry ();
                    return true;
                }
                if (keyval == Gdk.Key.Escape && panel_reveal.reveal_child) {
                    hide_panel ();
                    return true;
                }
                return false;
            });
            ((Widget) this).add_controller (keys);
            map.grab_focus ();
        }

        private SimpleAction copy_coords_action;
        private SimpleAction copy_link_action;
        private SimpleAction layer_action;

        private void install_actions () {
            var close_action = new SimpleAction ("close", null);
            close_action.activate.connect (() => close ());
            add_action (close_action);
            var find = new SimpleAction ("find", null);
            find.activate.connect (() => search.grab_focus_entry ());
            add_action (find);
            copy_coords_action = new SimpleAction ("copy-coordinates", null);
            copy_coords_action.activate.connect (() => {
                if (map.pin != null) get_clipboard ().set_text (Geo.format_coords (map.pin.lat, map.pin.lon));
            });
            add_action (copy_coords_action);
            copy_link_action = new SimpleAction ("copy-link", null);
            copy_link_action.activate.connect (() => {
                if (map.pin == null) return;
                char[] b1 = new char[32];
                char[] b2 = new char[32];
                string lat = map.pin.lat.format (b1, "%.6f");
                string lon = map.pin.lon.format (b2, "%.6f");
                get_clipboard ().set_text ("https://www.openstreetmap.org/?mlat=%s&mlon=%s#map=17/%s/%s".printf (lat, lon, lat, lon));
            });
            add_action (copy_link_action);
            update_place_actions ();
            var zin = new SimpleAction ("zoom-in", null);
            zin.activate.connect (() => map.zoom_in ());
            add_action (zin);
            var zout = new SimpleAction ("zoom-out", null);
            zout.activate.connect (() => map.zoom_out ());
            add_action (zout);
            layer_action = new SimpleAction.stateful ("layer", VariantType.STRING, new Variant.string (map.tiles.source.id));
            layer_action.activate.connect ((param) => {
                foreach (var s in TileSource.all ()) {
                    if (s.id == param.get_string ()) set_layer (s);
                }
            });
            add_action (layer_action);
            var locate_action = new SimpleAction ("locate", null);
            locate_action.activate.connect (() => locate ());
            add_action (locate_action);
            var directions = new SimpleAction ("directions", null);
            directions.activate.connect (() => open_route (null, null));
            add_action (directions);
            var favs = new SimpleAction ("favorites", null);
            favs.activate.connect (() => show_favorites ());
            add_action (favs);
        }

        private void update_place_actions () {
            copy_coords_action.set_enabled (map.pin != null);
            copy_link_action.set_enabled (map.pin != null);
        }

        private void set_layer (TileSource src) {
            map.set_source (src);
            layer_action.set_state (new Variant.string (src.id));
            update_attribution ();
            save_state ();
        }

        private uint save_id;

        private void schedule_save () {
            if (save_id != 0) Source.remove (save_id);
            save_id = Timeout.add (1500, () => {
                save_id = 0;
                save_state ();
                return Source.REMOVE;
            });
        }

        private void save_state () {
            double lat, lon;
            map.center (out lat, out lon);
            state.set_double ("View", "lat", lat);
            state.set_double ("View", "lon", lon);
            state.set_double ("View", "zoom", map.zoom);
            state.set_string ("View", "layer", map.tiles.source.id);
            DirUtils.create_with_parents (Path.get_dirname (state_path), 0700);
            try {
                state.save_to_file (state_path);
            } catch (Error e) {
            }
        }

        private void update_attribution () {
            attribution.label = "<a href=\"https://www.openstreetmap.org/copyright\">%s</a>".printf (Markup.escape_text (map.tiles.source.attribution));
        }

        private void show_together_menu () {
            var menu = new ContextMenu (overlay);
            Graphene.Rect bounds;
            if (together_bubble.compute_bounds (overlay, out bounds)) {
                var rect = Gdk.Rectangle ();
                rect.x = (int) bounds.origin.x;
                rect.y = (int) bounds.origin.y;
                rect.width = (int) bounds.size.width;
                rect.height = (int) bounds.size.height;
                menu.pointing_to = rect;
            }
            menu.position = PositionType.BOTTOM;
            if (together != null) {
                menu.add_item (_("Shared Plan"), "mark-location-symbolic", () => show_plan ());
                foreach (string name in together.session.people) {
                    string who = name;
                    menu.add_item (_("Go to %s's View").printf (who), "avatar-default-symbolic", () => {
                        var peer = together != null ? together.peer (who) : null;
                        if (peer != null) map.fly_to (peer.lat, peer.lon, double.max (map.zoom, 12));
                    });
                }
                if (together.hosting) menu.add_item (_("Invite More People…"), "system-users-symbolic", () => invite_together ());
                menu.add_item (_("Stop Planning Together"), "process-stop-symbolic", () => stop_together ());
            } else {
                menu.add_item (_("Plan Together…"), "system-users-symbolic", () => start_together (false));
                menu.add_item (_("Plan Together to View…"), "system-users-symbolic", () => start_together (true));
            }
            menu.closed.connect (() => Idle.add (() => {
                menu.unparent ();
                return Source.REMOVE;
            }));
            menu.popup ();
        }

        private void start_together (bool view_only) {
            var t = new PlanTogether (_("Trip Plan"), true);
            if (origin != null || destination != null) t.set_route (origin, destination, mode);
            together_pending = t;
            together_view_only = view_only;
            invite_together ();
        }

        private void invite_together () {
            var t = together ?? together_pending;
            if (t == null) return;
            Singularity.Collab.Client.pick (together_bubble, true, (person) => {
                t.session.share_with.begin (person, together_view_only, (obj, res) => {
                    try {
                        t.session.share_with.end (res);
                        if (together == null) {
                            together_pending = null;
                            attach_together (t);
                        }
                    } catch (Error e) {
                        warning ("together: %s", e.message);
                    }
                });
            });
        }

        public void attach_together (PlanTogether t) {
            together = t;
            map.peers = t.peer_views ();
            t.people_changed.connect (() => map.queue_draw ());
            t.places_changed.connect (() => {
                if (panel_kind == "plan") show_plan ();
                else if (panel_kind == "place" && map.pin != null) show_place (map.pin, false);
            });
            t.route_changed.connect (follow_shared_route);
            t.ended.connect (() => {
                if (together == t) drop_together ();
            });
            together_bubble.add_css_class ("accent");
            send_view ();
            if (!t.hosting) {
                if (t.has_route ()) follow_shared_route ();
                else show_plan ();
            }
        }

        private void drop_together () {
            together = null;
            map.peers = null;
            map.queue_draw ();
            together_bubble.remove_css_class ("accent");
            if (panel_kind == "plan") hide_panel ();
        }

        private void stop_together () {
            if (together == null) return;
            var t = together;
            drop_together ();
            t.stop.begin ();
        }

        private void schedule_view () {
            if (together == null || view_timeout != 0) return;
            view_timeout = Timeout.add (250, () => {
                view_timeout = 0;
                send_view ();
                return Source.REMOVE;
            });
        }

        private void send_view () {
            if (together == null) return;
            double lat, lon;
            map.center (out lat, out lon);
            together.show_view (lat, lon, map.zoom);
        }

        private void follow_shared_route () {
            if (together == null) return;
            var from = together.route_place ("from");
            var to = together.route_place ("to");
            if (from == null && to == null) return;
            applying_route = true;
            origin = from;
            destination = to;
            mode = together.route_mode ();
            build_route_panel ();
            compute_route ();
            applying_route = false;
        }

        private void show_plan () {
            if (together == null) return;
            panel_kind = "plan";
            clear_panel ();
            panel.append (panel_header (_("Shared Plan")));
            Gee.Map<string, string> by;
            var list = together.places (out by);
            if (list.size == 0) {
                panel.append (status (together.read_only
                    ? _("Places added to the plan appear here.")
                    : _("Open a place and choose Add to Plan. Everyone planning with you sees it here.")));
                map.markers.clear ();
                map.queue_draw ();
                show_panel ();
                return;
            }
            var box = new ListBox ();
            box.add_css_class ("maps-results");
            box.selection_mode = SelectionMode.NONE;
            map.markers.clear ();
            foreach (var p in list) {
                map.markers.add (p);
                var row = new ListBoxRow ();
                var inner = new Box (Orientation.HORIZONTAL, 10);
                inner.append (new Image.from_icon_name ("mark-location-symbolic"));
                var texts = new Box (Orientation.VERTICAL, 2);
                var name = new Label (p.name);
                name.xalign = 0;
                name.add_css_class ("heading");
                texts.append (name);
                string who = by[p.key ()] ?? "";
                var d = new Label (who != "" ? _("Added by %s").printf (who) : p.detail);
                d.xalign = 0;
                d.ellipsize = Pango.EllipsizeMode.END;
                d.add_css_class ("dim-label");
                d.add_css_class ("caption");
                texts.append (d);
                inner.append (texts);
                row.child = inner;
                row.set_data<Place> ("place", p);
                box.append (row);
            }
            box.row_activated.connect ((row) => show_place (row.get_data<Place> ("place"), true));
            panel.append (box);
            map.queue_draw ();
            show_panel ();
        }

        private void clear_panel () {
            Widget? c;
            while ((c = panel.get_first_child ()) != null) panel.remove (c);
        }

        private void hide_panel () {
            panel_reveal.reveal_child = false;
            map.left_inset = 0;
        }

        private void show_panel () {
            panel_reveal.reveal_child = true;
            map.left_inset = get_width () > 800 ? 400 : 0;
        }

        private Box panel_header (string title, string? back = null) {
            var head = new Box (Orientation.HORIZONTAL, 6);
            var l = new Label (title);
            l.add_css_class ("maps-panel-title");
            l.xalign = 0;
            l.hexpand = true;
            l.ellipsize = Pango.EllipsizeMode.END;
            head.append (l);
            var close = new Button.from_icon_name ("window-close-symbolic");
            close.add_css_class ("flat");
            close.add_css_class ("circular");
            close.tooltip_text = _("Close");
            close.clicked.connect (() => {
                hide_panel ();
                if (route != null) {
                    route = null;
                    map.route = null;
                    map.queue_draw ();
                }
            });
            head.append (close);
            return head;
        }

        private Label status (string text) {
            var l = new Label (text);
            l.add_css_class ("dim-label");
            l.wrap = true;
            l.xalign = 0;
            return l;
        }

        private StatusPage panel_status (string icon_name, string title, string description, string action, owned WelcomePage.ActionCallback callback) {
            var sp = new StatusPage ();
            sp.icon_name = icon_name;
            sp.title = title;
            sp.description = description;
            WelcomePage.ActionCallback cb = (owned) callback;
            var b = new Button.with_label (action);
            b.halign = Align.CENTER;
            b.add_css_class ("pill");
            b.add_css_class ("suggested-action");
            b.clicked.connect (() => cb ());
            sp.child = b;
            return sp;
        }

        private void run_search (string text, bool live = false) {
            string q = text.strip ();
            if (q == "") return;
            int serial = ++search_serial;
            if (!live) {
                clear_panel ();
                panel.append (panel_header (_("Results")));
                var spin = new Spinner ();
                spin.spinning = true;
                panel.append (spin);
                show_panel ();
                panel_kind = "searching";
                panel_query = q;
            }
            double lat, lon;
            map.center (out lat, out lon);
            Search.query.begin (q, lat, lon, (o, res) => {
                if (serial != search_serial) return;
                try {
                    var list = Search.query.end (res);
                    show_results (list);
                } catch (Error e) {
                    search_failed (q, e.message);
                }
            });
        }

        private void search_failed (string q, string message) {
            clear_panel ();
            panel.append (panel_header (_("Results")));
            panel.append (panel_status ("network-error", _("Search Not Available"), message, _("Try Again"), () => run_search (q)));
            show_panel ();
            panel_kind = "search-failed";
            panel_query = q;
            panel_message = message;
        }

        private void show_results (Gee.List<Place> list, bool fly = true) {
            panel_kind = "results";
            results = list;
            clear_panel ();
            panel.append (panel_header (_("Results")));
            map.markers.clear ();
            if (list.size == 0) {
                panel.append (panel_status ("system-search", _("No Places Found"), _("No places match your search."), _("Clear Search"), () => {
                    search.clear ();
                    hide_panel ();
                }));
                show_panel ();
                map.queue_draw ();
                return;
            }
            var box = new ListBox ();
            box.add_css_class ("maps-results");
            box.selection_mode = SelectionMode.NONE;
            foreach (var p in list) {
                map.markers.add (p);
                var row = new ListBoxRow ();
                var inner = new Box (Orientation.HORIZONTAL, 10);
                var icon = new Image.from_icon_name ("mark-location-symbolic");
                icon.valign = Align.START;
                icon.margin_top = 2;
                inner.append (icon);
                var texts = new Box (Orientation.VERTICAL, 2);
                texts.hexpand = true;
                var name = new Label (p.name);
                name.xalign = 0;
                name.wrap = true;
                name.add_css_class ("heading");
                texts.append (name);
                string sub = string.joinv (" · ", non_empty ({ p.category, p.detail }));
                if (sub != "") {
                    var s = new Label (sub);
                    s.xalign = 0;
                    s.wrap = true;
                    s.add_css_class ("dim-label");
                    s.add_css_class ("caption");
                    texts.append (s);
                }
                inner.append (texts);
                row.child = inner;
                row.set_data<Place> ("place", p);
                box.append (row);
            }
            box.row_activated.connect ((row) => show_place (row.get_data<Place> ("place"), true));
            panel.append (box);
            show_panel ();
            if (!fly) {
                map.queue_draw ();
                return;
            }
            double s = 90, n = -90, w = 180, e = -180;
            foreach (var p in list) {
                s = double.min (s, p.lat);
                n = double.max (n, p.lat);
                w = double.min (w, p.lon);
                e = double.max (e, p.lon);
            }
            if (list.size == 1) focus_place (list[0]);
            else if (n - s < 30 && e - w < 60) map.fit (s, w, n, e);
            map.queue_draw ();
        }

        private static string[] non_empty (string[] items) {
            string[] out_v = {};
            foreach (string s in items) if (s.strip () != "") out_v += s.strip ();
            return out_v;
        }

        private void focus_place (Place p) {
            if (p.extent != null) {
                map.fit (p.extent[3], p.extent[0], p.extent[1], p.extent[2]);
                return;
            }
            map.fly_to (p.lat, p.lon, double.max (map.zoom, 16));
        }

        private void what_is_here (double lat, double lon) {
            var p = new Place (_("Dropped Pin"), Geo.format_coords (lat, lon), lat, lon);
            show_place (p, false);
            Search.reverse.begin (lat, lon, (int) map.zoom, (o, res) => {
                try {
                    var found = Search.reverse.end (res);
                    found.lat = lat;
                    found.lon = lon;
                    if (map.pin == p) show_place (found, false);
                } catch (Error e) {
                }
            });
        }

        public void show_place (Place p, bool fly) {
            map.pin = p;
            update_place_actions ();
            map.queue_draw ();
            if (fly) focus_place (p);
            panel_kind = "place";
            clear_panel ();
            panel.append (panel_header (p.name));
            if (p.category != "" || p.detail != "") {
                var sub = status (string.joinv ("\n", non_empty ({ p.category, p.detail })));
                sub.selectable = true;
                panel.append (sub);
            }
            var coords = new Box (Orientation.HORIZONTAL, 6);
            var cl = new Label (Geo.format_coords (p.lat, p.lon));
            cl.add_css_class ("maps-coords");
            cl.selectable = true;
            cl.hexpand = true;
            cl.xalign = 0;
            coords.append (cl);
            var copy = new Button.from_icon_name ("edit-copy-symbolic");
            copy.add_css_class ("flat");
            copy.tooltip_text = _("Copy Coordinates");
            copy.clicked.connect (() => get_clipboard ().set_text (Geo.format_coords (p.lat, p.lon)));
            coords.append (copy);
            panel.append (coords);
            if (!located_lat.is_nan ()) {
                panel.append (status (_("%s away").printf (Geo.format_distance (Geo.distance (located_lat, located_lon, p.lat, p.lon)))));
            }
            var actions = new Box (Orientation.HORIZONTAL, 8);
            var dir = new Button.with_label (_("Directions"));
            dir.add_css_class ("suggested-action");
            dir.add_css_class ("pill");
            dir.clicked.connect (() => open_route (null, p));
            actions.append (dir);
            bool fav = favorites.contains (p);
            var star = new Button.from_icon_name (fav ? "starred-symbolic" : "non-starred-symbolic");
            star.add_css_class ("maps-round");
            star.tooltip_text = fav ? _("Remove from Favorites") : _("Add to Favorites");
            star.clicked.connect (() => {
                favorites.toggle (p);
                show_place (p, false);
            });
            actions.append (star);
            if (together != null && !together.read_only) {
                bool planned = together.has_place (p);
                var plan = new Button.from_icon_name (planned ? "list-remove-symbolic" : "list-add-symbolic");
                plan.add_css_class ("maps-round");
                plan.tooltip_text = planned ? _("Remove from Plan") : _("Add to Plan");
                plan.update_property (AccessibleProperty.LABEL, plan.tooltip_text, -1);
                plan.clicked.connect (() => {
                    if (together == null) return;
                    if (together.has_place (p)) together.remove_place (p);
                    else together.add_place (p, Environment.get_real_name ());
                    show_place (p, false);
                });
                actions.append (plan);
            }
            var share = new Button.from_icon_name ("send-to-symbolic");
            share.add_css_class ("maps-round");
            share.tooltip_text = _("Copy Link");
            char[] b1 = new char[32];
            char[] b2 = new char[32];
            string link = "https://www.openstreetmap.org/?mlat=%s&mlon=%s#map=17/%s/%s".printf (p.lat.format (b1, "%.6f"), p.lon.format (b2, "%.6f"), p.lat.format (new char[32], "%.6f"), p.lon.format (new char[32], "%.6f"));
            share.clicked.connect (() => get_clipboard ().set_text (link));
            actions.append (share);
            var photos = new Button.from_icon_name ("image-x-generic-symbolic");
            photos.add_css_class ("maps-round");
            photos.tooltip_text = _("Photos Taken Here");
            photos.update_property (AccessibleProperty.LABEL, _("Photos Taken Here"), -1);
            double plat = p.lat, plon = p.lon;
            photos.clicked.connect (() => Singularity.ShareTargets.activate_app_action.begin ("dev.sinty.photos", "show-place", new Variant ("(dd)", plat, plon)));
            photos.visible = Singularity.Capabilities.has_app ("dev.sinty.photos");
            actions.append (photos);
            var web = new Button.from_icon_name ("web-browser-symbolic");
            web.add_css_class ("maps-round");
            web.tooltip_text = _("Open in OpenStreetMap");
            web.clicked.connect (() => new UriLauncher (link).launch.begin (this, null));
            actions.append (web);
            panel.append (actions);
            show_panel ();
        }

        private void locate () {
            locate_bubble.sensitive = false;
            var loc = new Locator ();
            loc.locate.begin ((o, res) => {
                locate_bubble.sensitive = true;
                try {
                    double lat, lon, acc;
                    loc.locate.end (res, out lat, out lon, out acc);
                    located_lat = lat;
                    located_lon = lon;
                    map.location_lat = lat;
                    map.location_lon = lon;
                    map.location_accuracy = acc;
                    double z = acc < 100 ? 16 : (acc < 1000 ? 14 : (acc < 10000 ? 12 : 9));
                    map.fly_to (lat, lon, z);
                } catch (Error e) {
                    location_failed ();
                }
            });
        }

        private void location_failed () {
            clear_panel ();
            panel.append (panel_header (_("Location")));
            panel.append (panel_status ("find-location", _("Location Not Available"), _("Turn on Location Services in Settings, or search for a place."), _("Try Again"), () => locate ()));
            show_panel ();
            panel_kind = "location";
        }

        private void show_layers () {
            var menu = new ContextMenu (overlay);
            Graphene.Rect bounds;
            if (layers_bubble.compute_bounds (overlay, out bounds)) {
                var rect = Gdk.Rectangle ();
                rect.x = (int) bounds.origin.x;
                rect.y = (int) bounds.origin.y;
                rect.width = (int) bounds.size.width;
                rect.height = (int) bounds.size.height;
                menu.pointing_to = rect;
            }
            menu.position = PositionType.BOTTOM;
            foreach (var s in TileSource.all ()) {
                var src = s;
                menu.add_item (s.name, map.tiles.source.id == s.id ? "object-select-symbolic" : null, () => set_layer (src));
            }
            menu.closed.connect (() => Idle.add (() => {
                menu.unparent ();
                return Source.REMOVE;
            }));
            menu.popup ();
        }

        private void show_favorites () {
            panel_kind = "favorites";
            clear_panel ();
            if (favorites.places.size == 0) {
                panel.append (panel_header (""));
                var wp = new WelcomePage ();
                wp.is_section = true;
                wp.embedded = true;
                wp.title = _("Favorite Places");
                wp.subtitle = _("Places you mark with the star appear here");
                wp.add_action ("system-search", _("Search for a Place"), _("Find a town, an address or a shop"), () => search.grab_focus_entry ());
                wp.add_action ("find-location", _("Show My Location"), _("Center the map where you are"), () => locate ());
                panel.append (wp);
                show_panel ();
                return;
            }
            panel.append (panel_header (_("Favorite Places")));
            var box = new ListBox ();
            box.add_css_class ("maps-results");
            box.selection_mode = SelectionMode.NONE;
            map.markers.clear ();
            foreach (var p in favorites.places) {
                map.markers.add (p);
                var row = new ListBoxRow ();
                var inner = new Box (Orientation.HORIZONTAL, 10);
                inner.append (new Image.from_icon_name ("starred-symbolic"));
                var texts = new Box (Orientation.VERTICAL, 2);
                var name = new Label (p.name);
                name.xalign = 0;
                name.add_css_class ("heading");
                texts.append (name);
                if (p.detail != "") {
                    var d = new Label (p.detail);
                    d.xalign = 0;
                    d.ellipsize = Pango.EllipsizeMode.END;
                    d.add_css_class ("dim-label");
                    d.add_css_class ("caption");
                    texts.append (d);
                }
                inner.append (texts);
                row.child = inner;
                row.set_data<Place> ("place", p);
                box.append (row);
            }
            box.row_activated.connect ((row) => show_place (row.get_data<Place> ("place"), true));
            panel.append (box);
            map.queue_draw ();
            show_panel ();
        }

        private Entry place_entry (string placeholder, Place? value, bool is_origin) {
            var e = new Entry ();
            e.placeholder_text = placeholder;
            e.text = value != null ? value.name : "";
            e.hexpand = true;
            e.activate.connect (() => pick_place (e, is_origin));
            return e;
        }

        private void pick_place (Entry e, bool is_origin) {
            string q = e.text.strip ();
            if (q == "") return;
            double lat, lon;
            map.center (out lat, out lon);
            Search.query.begin (q, lat, lon, (o, res) => {
                try {
                    var list = Search.query.end (res);
                    if (list.size == 0) return;
                    var menu = new ContextMenu (e);
                    menu.position = PositionType.BOTTOM;
                    int shown = 0;
                    foreach (var p in list) {
                        if (shown++ >= 8) break;
                        var place = p;
                        string where = p.detail != "" ? p.detail.split (",")[0].strip () : "";
                        if (p.detail.split (",").length > 2) where = p.detail.split (",")[p.detail.split (",").length - 3].strip ();
                        menu.add_item (where != "" && where != p.name ? "%s · %s".printf (p.name, where) : p.name, "mark-location-symbolic", () => {
                            if (is_origin) origin = place;
                            else destination = place;
                            e.text = place.name;
                            compute_route ();
                        });
                    }
                    menu.closed.connect (() => Idle.add (() => {
                        menu.unparent ();
                        return Source.REMOVE;
                    }));
                    menu.popup ();
                } catch (Error err) {
                }
            });
        }

        private void open_route (Place? from, Place? to) {
            if (to != null) destination = to;
            if (from != null) origin = from;
            if (origin == null && !located_lat.is_nan ()) origin = new Place (_("My Location"), "", located_lat, located_lon);
            build_route_panel ();
            compute_route ();
        }

        private Box? route_results;

        private void build_route_panel () {
            panel_kind = "route";
            clear_panel ();
            panel.append (panel_header (_("Directions")));
            var modes = new Box (Orientation.HORIZONTAL, 4);
            modes.add_css_class ("maps-modes");
            ToggleButton? first = null;
            Mode[] all = { Mode.CAR, Mode.BIKE, Mode.FOOT };
            string[] icons = { "maps-car-symbolic", "maps-bike-symbolic", "maps-walk-symbolic" };
            for (int i = 0; i < all.length; i++) {
                var tb = new ToggleButton ();
                var inner = new Box (Orientation.HORIZONTAL, 6);
                inner.append (new Image.from_icon_name (icons[i]));
                inner.append (new Label (all[i].label ()));
                tb.child = inner;
                tb.add_css_class ("maps-mode");
                if (first == null) first = tb;
                else tb.group = first;
                tb.active = all[i] == mode;
                var m = all[i];
                tb.toggled.connect (() => {
                    if (!tb.active) return;
                    mode = m;
                    compute_route ();
                });
                modes.append (tb);
            }
            panel.append (modes);
            var fields = new Box (Orientation.HORIZONTAL, 6);
            var col = new Box (Orientation.VERTICAL, 6);
            col.hexpand = true;
            var from_e = place_entry (_("From"), origin, true);
            var to_e = place_entry (_("To"), destination, false);
            col.append (from_e);
            col.append (to_e);
            fields.append (col);
            var swap = new Button.from_icon_name ("maps-swap-symbolic");
            swap.add_css_class ("flat");
            swap.valign = Align.CENTER;
            swap.tooltip_text = _("Swap");
            swap.clicked.connect (() => {
                var t = origin;
                origin = destination;
                destination = t;
                build_route_panel ();
                compute_route ();
            });
            fields.append (swap);
            panel.append (fields);
            route_results = new Box (Orientation.VERTICAL, 6);
            panel.append (route_results);
            show_panel ();
        }

        private void compute_route () {
            if (route_results == null) return;
            if (together != null && !applying_route && !together.read_only) together.set_route (origin, destination, mode);
            Widget? c;
            while ((c = route_results.get_first_child ()) != null) route_results.remove (c);
            if (origin == null || destination == null) {
                route_results.append (status (_("Choose where you start and where you are going. You can also right-click the map.")));
                return;
            }
            var spin = new Spinner ();
            spin.spinning = true;
            route_results.append (spin);
            var from = origin, to = destination;
            Router.find.begin (from, to, mode, (o, res) => {
                if (from != origin || to != destination) return;
                try {
                    show_route (Router.find.end (res), to, true);
                } catch (Error e) {
                    while ((c = route_results.get_first_child ()) != null) route_results.remove (c);
                    map.route = null;
                    route_results.append (status (e.message));
                }
                map.queue_draw ();
            });
        }

        private void show_route (Route found, Place to, bool fly) {
            Widget? c;
            while ((c = route_results.get_first_child ()) != null) route_results.remove (c);
            route = found;
            map.route = route.points;
            map.pin = to;
            update_place_actions ();
            map.markers.clear ();
            if (fly) map.fit (route.south, route.west, route.north, route.east);
            var summary = new Label ("%s · %s".printf (Geo.format_duration (route.duration), Geo.format_distance (route.distance)));
            summary.add_css_class ("maps-route-summary");
            summary.xalign = 0;
            route_results.append (summary);
            var list = new ListBox ();
            list.add_css_class ("maps-steps");
            list.selection_mode = SelectionMode.NONE;
            foreach (var st in route.steps) {
                var row = new Box (Orientation.HORIZONTAL, 10);
                row.margin_top = row.margin_bottom = 6;
                var ic = new Image.from_icon_name (st.icon);
                ic.valign = Align.START;
                row.append (ic);
                var t = new Label (st.text);
                t.wrap = true;
                t.xalign = 0;
                t.hexpand = true;
                row.append (t);
                if (st.distance > 0) {
                    var d = new Label (Geo.format_distance (st.distance));
                    d.add_css_class ("dim-label");
                    d.add_css_class ("caption");
                    d.valign = Align.START;
                    row.append (d);
                }
                list.append (row);
            }
            route_results.append (list);
            var credit = new Label (_("Routes by OSRM with OpenStreetMap data"));
            credit.add_css_class ("dim-label");
            credit.add_css_class ("caption");
            route_results.append (credit);
        }

        internal MapView agent_map () {
            return map;
        }

        internal Route? agent_route () {
            return route;
        }

        internal Place? agent_origin () {
            return origin;
        }

        internal Place? agent_destination () {
            return destination;
        }

        internal Mode agent_mode () {
            return mode;
        }

        internal void agent_directions (Place from, Place to, Mode m) {
            origin = from;
            destination = to;
            mode = m;
            build_route_panel ();
            compute_route ();
        }

        internal void agent_layer (TileSource src) {
            set_layer (src);
        }

        internal void agent_view (double lat, double lon, double z) {
            map.fly_to (lat, lon, z);
        }

        public Variant save_migration () {
            var d = new VariantDict ();
            d.insert_value ("layer", new Variant.string (map.tiles.source.id));
            d.insert_value ("view", new Variant ("(ddd)", map.center_x, map.center_y, map.zoom));
            d.insert_value ("located", new Variant ("(ddd)", located_lat, located_lon, map.location_accuracy));
            d.insert_value ("panel", new Variant ("(sss)", panel_kind, panel_query, panel_message));
            d.insert_value ("results", places_variant (results));
            d.insert_value ("markers", places_variant (map.markers));
            d.insert_value ("mode", new Variant.int32 ((int) mode));
            if (map.pin != null) d.insert_value ("pin", map.pin.to_variant ());
            if (origin != null) d.insert_value ("origin", origin.to_variant ());
            if (destination != null) d.insert_value ("destination", destination.to_variant ());
            if (route != null) d.insert_value ("route", route.to_variant ());
            if (map.route != null) d.insert_value ("path", new Variant.array (VariantType.DOUBLE, doubles (map.route)));
            return d.end ();
        }

        private static Variant[] doubles (double[] values) {
            Variant[] out_v = {};
            foreach (double v in values) out_v += new Variant.double (v);
            return out_v;
        }

        private static Variant places_variant (Gee.List<Place> places) {
            var b = new VariantBuilder (new VariantType ("a" + Place.TYPE));
            foreach (var p in places) b.add_value (p.to_variant ());
            return b.end ();
        }

        private static Gee.List<Place> places_of (VariantDict d, string key) {
            var list = new Gee.ArrayList<Place> ();
            var v = d.lookup_value (key, new VariantType ("a" + Place.TYPE));
            if (v == null) return list;
            for (size_t i = 0; i < v.n_children (); i++) list.add (Place.from_variant (v.get_child_value (i)));
            return list;
        }

        private static Place? place_of (VariantDict d, string key) {
            var v = d.lookup_value (key, new VariantType (Place.TYPE));
            return v != null ? Place.from_variant (v) : null;
        }

        public void restore_migration (Variant data) {
            var d = new VariantDict (data);
            var layer = d.lookup_value ("layer", VariantType.STRING);
            foreach (var s in TileSource.all ()) {
                if (layer != null && s.id == layer.get_string () && s.id != map.tiles.source.id) set_layer (s);
            }
            var located = d.lookup_value ("located", new VariantType ("(ddd)"));
            if (located != null) {
                double accuracy;
                located.get ("(ddd)", out located_lat, out located_lon, out accuracy);
                map.location_lat = located_lat;
                map.location_lon = located_lon;
                map.location_accuracy = accuracy;
            }
            var m = d.lookup_value ("mode", VariantType.INT32);
            if (m != null) mode = (Mode) m.get_int32 ();
            origin = place_of (d, "origin");
            destination = place_of (d, "destination");
            var found = d.lookup_value ("route", new VariantType (Route.TYPE));
            route = found != null ? Route.from_variant (found) : null;
            results = places_of (d, "results");
            string kind = "";
            var p = d.lookup_value ("panel", new VariantType ("(sss)"));
            if (p != null) p.get ("(sss)", out kind, out panel_query, out panel_message);
            var pin = place_of (d, "pin");
            switch (kind) {
                case "results":
                    show_results (results, false);
                    break;
                case "place":
                    if (pin != null) show_place (pin, false);
                    break;
                case "favorites":
                    show_favorites ();
                    break;
                case "route":
                    build_route_panel ();
                    if (route != null && destination != null) show_route (route, destination, false);
                    else compute_route ();
                    break;
                case "location":
                    location_failed ();
                    break;
                case "search-failed":
                    search_failed (panel_query, panel_message);
                    break;
                case "searching":
                    run_search (panel_query);
                    break;
            }
            map.pin = pin;
            map.markers.clear ();
            map.markers.add_all (places_of (d, "markers"));
            var path = d.lookup_value ("path", new VariantType ("ad"));
            map.route = path != null ? (double[]) path : null;
            update_place_actions ();
            var view = d.lookup_value ("view", new VariantType ("(ddd)"));
            if (view != null) {
                double cx, cy, z;
                view.get ("(ddd)", out cx, out cy, out z);
                map.set_center (0, 0, z);
                map.center_x = cx;
                map.center_y = cy;
            }
            map.queue_draw ();
        }

        public void open_geo (string uri) {
            string rest = uri.substring (4);
            string q = "";
            int qi = rest.index_of ("?q=");
            if (qi >= 0) {
                q = Uri.unescape_string (rest.substring (qi + 3).replace ("+", " ")) ?? "";
                int amp = q.index_of ("&");
                if (amp >= 0) q = q.substring (0, amp);
                rest = rest.substring (0, qi);
            }
            int semi = rest.index_of (";");
            if (semi >= 0) rest = rest.substring (0, semi);
            double lat, lon;
            bool has_coords = Geo.parse_coords (rest, out lat, out lon) && !(lat == 0 && lon == 0);
            if (q != "") {
                int paren = q.index_of ("(");
                if (paren > 0 && has_coords) q = q.substring (0, paren).strip ();
                search.text = q;
                if (!has_coords) {
                    run_search (q);
                    return;
                }
            }
            if (has_coords) {
                var p = new Place (q != "" ? q : _("Shared Location"), Geo.format_coords (lat, lon), lat, lon);
                show_place (p, true);
            }
        }
    }
}
