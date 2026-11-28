//go:build android && !no_svr

package main

/*
#include <jni.h>
#include <stdlib.h>

extern char* MuzikoStartServer(char* cfgJSON);
extern void MuzikoStopServer(char* idC);
extern char* MuzikoServerAddr(char* idC);
extern char* MuzikoServerLogs(void);
extern void MuzikoFreeString(char* s);
extern char* muziko_jni_to_utf8(JNIEnv* env, jstring js);
extern jstring muziko_jni_from_utf8(JNIEnv* env, const char* s);

JNIEXPORT jstring JNICALL Java_org_muziko_core_MuzikoService_nativeStartServer(
    JNIEnv* env, jclass cls, jstring jCfg) {
    (void)cls;
    char* cfg = muziko_jni_to_utf8(env, jCfg);
    char* res = MuzikoStartServer(cfg ? cfg : (char*)"{}");
    free(cfg);
    jstring out = muziko_jni_from_utf8(env, res);
    MuzikoFreeString(res);
    return out;
}

JNIEXPORT void JNICALL Java_org_muziko_core_MuzikoService_nativeStopServer(
    JNIEnv* env, jclass cls, jstring jHandle) {
    (void)cls;
    char* handle = muziko_jni_to_utf8(env, jHandle);
    MuzikoStopServer(handle);
    free(handle);
}

JNIEXPORT jstring JNICALL Java_org_muziko_core_MuzikoService_nativeServerAddr(
    JNIEnv* env, jclass cls, jstring jHandle) {
    (void)cls;
    char* handle = muziko_jni_to_utf8(env, jHandle);
    char* res = MuzikoServerAddr(handle);
    free(handle);
    jstring out = muziko_jni_from_utf8(env, res);
    MuzikoFreeString(res);
    return out;
}

JNIEXPORT jstring JNICALL Java_org_muziko_core_MuzikoService_nativeServerLogs(
    JNIEnv* env, jclass cls) {
    (void)cls;
    char* res = MuzikoServerLogs();
    jstring out = muziko_jni_from_utf8(env, res);
    MuzikoFreeString(res);
    return out;
}
*/
import "C"
