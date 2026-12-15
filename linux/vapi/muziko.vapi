[CCode (cheader_filename = "libmuziko.h")]
namespace MuzikoC {
    [CCode (cname = "MuzikoOpenService")]
    public static void* open_service (string music_dir);

    [CCode (cname = "MuzikoCloseService")]
    public static void close_service (string id);

    [CCode (cname = "MuzikoInvoke")]
    public static void* invoke (string id, string op, string args);

    [CCode (cname = "MuzikoReadLibraryPic")]
    public static void* read_library_pic (string id, string file, out int out_len);

    [CCode (cname = "MuzikoFreeString")]
    public static void free_string (void* ptr);
}
