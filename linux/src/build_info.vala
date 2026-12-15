namespace Muziko.BuildInfo {
    [CCode (cname = "muziko_build_app_id")]
    public extern unowned string app_id ();

    [CCode (cname = "muziko_build_version")]
    public extern unowned string version ();

    [CCode (cname = "muziko_build_time")]
    public extern unowned string build_time ();

    [CCode (cname = "muziko_build_arch")]
    public extern unowned string arch ();
}
