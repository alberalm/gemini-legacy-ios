# Gemini Legacy iOS — Makefile
# Targets jailbroken iPad 4 (armv7, iOS 10.x)
#
# Build targets:
#   make                     — builds both CLI tools
#   make gl_auth_test        — auth pipeline test tool
#   make gl_chat_test        — chat transport test tool
#
# After building, sign with entitlements:
#   ldid -Sentitlements.plist .theos/obj/debug/gl_auth_test
#   ldid -Sentitlements.plist .theos/obj/debug/gl_chat_test
#
# Deploy:
#   scp .theos/obj/debug/gl_auth_test .theos/obj/debug/gl_chat_test root@iPad:/usr/local/bin/

TARGET = iphone:clang:10.3:10.0
ARCHS = armv7

include $(THEOS)/makefiles/common.mk

# ─── Shared source lists ────────────────────────────────────────────────────

AUTH_SOURCES = \
	Sources/Auth/GLKeychainExtractor.m \
	Sources/Auth/GLOAuthBridge.m \
	Sources/Auth/GLAuthManager.m \
	Sources/Transport/GLGeminiSession.m

TRANSPORT_SOURCES = \
	Sources/Transport/GLGeminiTransport.m \
	Sources/Models/GLMessage.m \
	Sources/Models/GLConversation.m

COMMON_FRAMEWORKS = Foundation Security
COMMON_CFLAGS = -fobjc-arc -fno-optimize-sibling-calls -Wno-deprecated-declarations -Wno-nullability-completeness -Wno-unused-variable -I$(THEOS_PROJECT_DIR)/Sources

# ─── gl_auth_test — auth pipeline test ───────────────────────────────────────

TOOL_NAME = gl_auth_test gl_chat_test

gl_auth_test_FILES = Sources/Tools/gl_auth_test.m $(AUTH_SOURCES)
gl_auth_test_FRAMEWORKS = $(COMMON_FRAMEWORKS)
gl_auth_test_LIBRARIES = c++ c++abi
gl_auth_test_CFLAGS = $(COMMON_CFLAGS)
gl_auth_test_CODESIGN_FLAGS = -Sentitlements.plist
gl_auth_test_INSTALL_PATH = /usr/local/bin

# ─── gl_chat_test — chat transport test ──────────────────────────────────────

gl_chat_test_FILES = Sources/Tools/gl_chat_test.m $(AUTH_SOURCES) $(TRANSPORT_SOURCES)
gl_chat_test_FRAMEWORKS = $(COMMON_FRAMEWORKS)
gl_chat_test_LIBRARIES = c++ c++abi
gl_chat_test_CFLAGS = $(COMMON_CFLAGS)
gl_chat_test_CODESIGN_FLAGS = -Sentitlements.plist
gl_chat_test_INSTALL_PATH = /usr/local/bin

include $(THEOS_MAKE_PATH)/tool.mk
