//go:build android

package main

/*
#include <jni.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

extern char* MuzikoOpenService(char* musicDirC);
extern char* MuzikoInvoke(char* idC, char* opC, char* argsC);
extern char* MuzikoReadLibraryPic(char* idC, char* fileC, int* outLen);
extern void MuzikoCloseService(char* idC);
extern void MuzikoFreeString(char* s);

// 经 UTF-16 与标准 UTF-8 互转，避免 JNI NewStringUTF 遇 4 字节 Emoji/扩展汉字触发 ART CheckJNI 崩溃。
char* muziko_jni_to_utf8(JNIEnv* env, jstring js) {
    if (!js) return NULL;
    jsize n = (*env)->GetStringLength(env, js);
    const jchar* u16 = (*env)->GetStringChars(env, js, NULL);
    if (!u16) return NULL;
    char* out = (char*)malloc((size_t)n * 3 + 1);
    if (!out) {
        (*env)->ReleaseStringChars(env, js, u16);
        return NULL;
    }
    size_t w = 0;
    for (jsize i = 0; i < n; i++) {
        uint32_t cp = u16[i];
        if (cp >= 0xD800 && cp <= 0xDBFF && i + 1 < n && u16[i + 1] >= 0xDC00 && u16[i + 1] <= 0xDFFF) {
            cp = 0x10000 + ((cp - 0xD800) << 10) + (u16[++i] - 0xDC00);
        } else if (cp >= 0xD800 && cp <= 0xDFFF) {
            cp = 0xFFFD;
        }
        if (cp < 0x80) {
            out[w++] = (char)cp;
        } else if (cp < 0x800) {
            out[w++] = (char)(0xC0 | (cp >> 6));
            out[w++] = (char)(0x80 | (cp & 0x3F));
        } else if (cp < 0x10000) {
            out[w++] = (char)(0xE0 | (cp >> 12));
            out[w++] = (char)(0x80 | ((cp >> 6) & 0x3F));
            out[w++] = (char)(0x80 | (cp & 0x3F));
        } else {
            out[w++] = (char)(0xF0 | (cp >> 18));
            out[w++] = (char)(0x80 | ((cp >> 12) & 0x3F));
            out[w++] = (char)(0x80 | ((cp >> 6) & 0x3F));
            out[w++] = (char)(0x80 | (cp & 0x3F));
        }
    }
    out[w] = '\0';
    (*env)->ReleaseStringChars(env, js, u16);
    return out;
}

jstring muziko_jni_from_utf8(JNIEnv* env, const char* s) {
    if (!s || !*s) return (*env)->NewString(env, NULL, 0);
    size_t n = strlen(s);
    jchar* u16 = (jchar*)malloc((n + 1) * sizeof(jchar));
    if (!u16) return (*env)->NewString(env, NULL, 0);
    const unsigned char* p = (const unsigned char*)s;
    const unsigned char* end = p + n;
    jsize len = 0;
    while (p < end) {
        uint32_t cp = 0xFFFD;
        unsigned char c = *p;
        if (c < 0x80) {
            cp = c;
            p += 1;
        } else if ((c & 0xE0) == 0xC0 && p + 1 < end && (p[1] & 0xC0) == 0x80) {
            cp = ((uint32_t)(c & 0x1F) << 6) | (p[1] & 0x3F);
            p += 2;
        } else if ((c & 0xF0) == 0xE0 && p + 2 < end && (p[1] & 0xC0) == 0x80 && (p[2] & 0xC0) == 0x80) {
            cp = ((uint32_t)(c & 0x0F) << 12) | ((uint32_t)(p[1] & 0x3F) << 6) | (p[2] & 0x3F);
            p += 3;
        } else if ((c & 0xF8) == 0xF0 && p + 3 < end && (p[1] & 0xC0) == 0x80 && (p[2] & 0xC0) == 0x80 && (p[3] & 0xC0) == 0x80) {
            cp = ((uint32_t)(c & 0x07) << 18) | ((uint32_t)(p[1] & 0x3F) << 12) | ((uint32_t)(p[2] & 0x3F) << 6) | (p[3] & 0x3F);
            p += 4;
            if (cp > 0x10FFFF) cp = 0xFFFD;
        } else {
            p += 1;
        }
        if (cp <= 0xFFFF) {
            u16[len++] = (jchar)cp;
        } else {
            cp -= 0x10000;
            u16[len++] = (jchar)(0xD800 | (cp >> 10));
            u16[len++] = (jchar)(0xDC00 | (cp & 0x3FF));
        }
    }
    jstring out = (*env)->NewString(env, u16, len);
    free(u16);
    return out;
}

static jstring jni_invoke(JNIEnv* env, jstring jHandle, jstring jOp, jstring jArgs) {
    char* handle = muziko_jni_to_utf8(env, jHandle);
    char* op = muziko_jni_to_utf8(env, jOp);
    char* args = muziko_jni_to_utf8(env, jArgs);

    char* res = MuzikoInvoke(handle, op, args);

    free(handle);
    free(op);
    free(args);

    jstring out = muziko_jni_from_utf8(env, res);
    MuzikoFreeString(res);
    return out;
}

JNIEXPORT jstring JNICALL Java_org_muziko_player_EmbeddedCore_nativeOpenService(
    JNIEnv* env, jclass cls, jstring jMusic) {
    (void)cls;
    char* music = muziko_jni_to_utf8(env, jMusic);
    char* res = MuzikoOpenService(music);
    free(music);
    jstring out = muziko_jni_from_utf8(env, res);
    MuzikoFreeString(res);
    return out;
}

JNIEXPORT jstring JNICALL Java_org_muziko_player_EmbeddedCore_nativeInvoke(
    JNIEnv* env, jclass cls, jstring jHandle, jstring jOp, jstring jArgs) {
    (void)cls;
    return jni_invoke(env, jHandle, jOp, jArgs);
}

JNIEXPORT jbyteArray JNICALL Java_org_muziko_player_EmbeddedCore_nativeReadLibraryPic(
    JNIEnv* env, jclass cls, jstring jHandle, jstring jFile) {
    (void)cls;
    char* handle = muziko_jni_to_utf8(env, jHandle);
    char* file = muziko_jni_to_utf8(env, jFile);
    int len = 0;
    char* raw = MuzikoReadLibraryPic(handle, file, &len);
    free(handle);
    free(file);
    if (!raw || len <= 0) {
        if (raw) MuzikoFreeString(raw);
        return NULL;
    }
    jbyteArray arr = (*env)->NewByteArray(env, (jsize)len);
    if (arr) {
        (*env)->SetByteArrayRegion(env, arr, 0, (jsize)len, (const jbyte*)raw);
    }
    MuzikoFreeString(raw);
    return arr;
}

JNIEXPORT void JNICALL Java_org_muziko_player_EmbeddedCore_nativeCloseService(
    JNIEnv* env, jclass cls, jstring jHandle) {
    (void)cls;
    char* handle = muziko_jni_to_utf8(env, jHandle);
    MuzikoCloseService(handle);
    free(handle);
}
*/
import "C"
