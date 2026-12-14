import Foundation

/// The scanner derives its name pattern from the iOS deprecation entries below.
/// Add each symbol with its SDK header and availability metadata.
enum APIDeprecationRules {
    struct Deprecation {
        var version: String
        /// Set only for a future deprecation explicitly announced by Apple.
        var upcoming: Bool = false
        var url: String
        var verifiedOn: String
        /// SDK header used to verify the deprecation version.
        var sdkHeader: String? = nil

        func observation(count: Int, symbol: String) -> String {
            L10n.format(upcoming ? "review.observation.upcoming_api" : "review.observation.deprecated_api",
                String(count), symbol, version)
        }
    }

    // Clang availability data from the iPhoneOS 27.1 SDK, checked on 2026-11-15.
    // Include classes, typedefs, C functions and constants with numeric deprecation versions.
    // API_TO_BE_DEPRECATED (100000) is a placeholder. Member availability applies only to that member.
    // Release status through iOS 27.0 was checked against Apple Releases on the same date.
    // Group names by framework, deprecation version and header.
    // Methods and properties require a known receiver type to avoid matching unrelated names.
    static let entries: [String: Deprecation] = {
        var result: [String: Deprecation] = [:]
        func add(_ framework: String, _ version: String, _ header: String, _ symbols: String) {
            for name in symbols.split(whereSeparator: \.isWhitespace) {
                let symbol = String(name)
                precondition(result[symbol] == nil, "Duplicate API deprecation rule: " + symbol)
                result[symbol] = Deprecation(version: version,
                    url: "https://developer.apple.com/documentation/" + framework.lowercased(),
                    verifiedOn: "2026-11-15", sdkHeader: framework + ".framework/Headers/" + header)
            }
        }
        add("AVFoundation", "27.0", "AVAssetDownloadTask.h", """
        AVAggregateAssetDownloadTask
        """)
        add("AVFoundation", "10.0", "AVCaptureStillImageOutput.h", """
        AVCaptureStillImageOutput
        """)
        add("Accounts", "15.0", "ACAccount.h", """
        ACAccount
        """)
        add("Accounts", "15.0", "ACAccountCredential.h", """
        ACAccountCredential
        """)
        add("Accounts", "15.0", "ACAccountStore.h", """
        ACAccountStore
        """)
        add("Accounts", "15.0", "ACAccountType.h", """
        ACAccountType
        """)
        add("AddressBook", "9.0", "ABAddressBook.h", """
        ABAddressBookAddRecord ABAddressBookCopyLocalizedLabel ABAddressBookCreate
        ABAddressBookCreateWithOptions ABAddressBookErrorDomain ABAddressBookGetAuthorizationStatus
        ABAddressBookHasUnsavedChanges ABAddressBookRef ABAddressBookRegisterExternalChangeCallback
        ABAddressBookRemoveRecord ABAddressBookRequestAccessCompletionHandler
        ABAddressBookRequestAccessWithCompletion ABAddressBookRevert ABAddressBookSave
        ABAddressBookUnregisterExternalChangeCallback ABExternalChangeCallback
        """)
        add("AddressBook", "9.0", "ABGroup.h", """
        ABAddressBookCopyArrayOfAllGroups ABAddressBookCopyArrayOfAllGroupsInSource ABAddressBookGetGroupCount
        ABAddressBookGetGroupWithRecordID ABGroupAddMember ABGroupCopyArrayOfAllMembers
        ABGroupCopyArrayOfAllMembersWithSortOrdering ABGroupCopySource ABGroupCreate ABGroupCreateInSource
        ABGroupRemoveMember
        """)
        add("AddressBook", "9.0", "ABMultiValue.h", """
        ABMultiValueAddValueAndLabel ABMultiValueCopyArrayOfAllValues ABMultiValueCopyLabelAtIndex
        ABMultiValueCopyValueAtIndex ABMultiValueCreateMutable ABMultiValueCreateMutableCopy
        ABMultiValueGetCount ABMultiValueGetFirstIndexOfValue ABMultiValueGetIdentifierAtIndex
        ABMultiValueGetIndexForIdentifier ABMultiValueGetPropertyType ABMultiValueIdentifier
        ABMultiValueInsertValueAndLabelAtIndex ABMultiValueRef ABMultiValueRemoveValueAndLabelAtIndex
        ABMultiValueReplaceLabelAtIndex ABMultiValueReplaceValueAtIndex ABMutableMultiValueRef
        """)
        add("AddressBook", "9.0", "ABPerson.h", """
        ABAddressBookCopyArrayOfAllPeople ABAddressBookCopyArrayOfAllPeopleInSource
        ABAddressBookCopyArrayOfAllPeopleInSourceWithSortOrdering ABAddressBookCopyPeopleWithName
        ABAddressBookGetPersonCount ABAddressBookGetPersonWithRecordID ABPersonComparePeopleByName
        ABPersonCompositeNameFormat ABPersonCopyArrayOfAllLinkedPeople
        ABPersonCopyCompositeNameDelimiterForRecord ABPersonCopyImageData ABPersonCopyImageDataWithFormat
        ABPersonCopyLocalizedPropertyName ABPersonCopySource ABPersonCreate ABPersonCreateInSource
        ABPersonCreatePeopleInSourceWithVCardRepresentation ABPersonCreateVCardRepresentationWithPeople
        ABPersonGetCompositeNameFormat ABPersonGetCompositeNameFormatForRecord ABPersonGetSortOrdering
        ABPersonGetTypeOfProperty ABPersonHasImageData ABPersonImageFormat ABPersonRemoveImageData
        ABPersonSetImageData ABPersonSortOrdering
        """)
        add("AddressBook", "9.0", "ABRecord.h", """
        ABPropertyID ABPropertyType ABRecordCopyCompositeName ABRecordCopyValue ABRecordGetRecordID
        ABRecordGetRecordType ABRecordID ABRecordRef ABRecordRemoveValue ABRecordSetValue ABRecordType
        """)
        add("AddressBook", "9.0", "ABSource.h", """
        ABAddressBookCopyArrayOfAllSources ABAddressBookCopyDefaultSource ABAddressBookGetSourceWithRecordID
        ABSourceType
        """)
        add("AddressBookUI", "9.0", "ABAddressFormatting.h", """
        ABCreateStringWithAddressDictionary
        """)
        add("AddressBookUI", "9.0", "ABNewPersonViewController.h", """
        ABNewPersonViewController
        """)
        add("AddressBookUI", "9.0", "ABPeoplePickerNavigationController.h", """
        ABPeoplePickerNavigationController
        """)
        add("AddressBookUI", "9.0", "ABPersonViewController.h", """
        ABPersonViewController
        """)
        add("AddressBookUI", "9.0", "ABUnknownPersonViewController.h", """
        ABUnknownPersonViewController
        """)
        add("AssetsLibrary", "9.0", "ALAsset.h", """
        ALAsset
        """)
        add("AssetsLibrary", "9.0", "ALAssetRepresentation.h", """
        ALAssetRepresentation
        """)
        add("AssetsLibrary", "9.0", "ALAssetsFilter.h", """
        ALAssetsFilter
        """)
        add("AssetsLibrary", "9.0", "ALAssetsGroup.h", """
        ALAssetsGroup ALAssetsGroupEnumerationResultsBlock
        """)
        add("AssetsLibrary", "9.0", "ALAssetsLibrary.h", """
        ALAssetsGroupType ALAssetsLibrary ALAssetsLibraryAccessFailureBlock
        ALAssetsLibraryAssetForURLResultBlock ALAssetsLibraryGroupResultBlock
        ALAssetsLibraryGroupsEnumerationResultsBlock ALAssetsLibraryWriteImageCompletionBlock
        ALAssetsLibraryWriteVideoCompletionBlock
        """)
        add("AudioToolbox", "13.0", "AUComponent.h", """
        AudioComponentGetLastActiveTime AudioOutputUnitGetHostIcon AudioOutputUnitPublish
        """)
        add("AudioToolbox", "14.0", "AUComponent.h", """
        AudioComponentGetIcon
        """)
        add("AudioToolbox", "8.0", "AudioFile.h", """
        AudioFileReadPackets
        """)
        add("AudioToolbox", "2.0", "AudioSession.h", """
        AudioSessionRemovePropertyListener
        """)
        add("AudioToolbox", "7.0", "AudioSession.h", """
        AudioSessionAddPropertyListener AudioSessionGetProperty AudioSessionGetPropertySize
        AudioSessionInitialize AudioSessionRemovePropertyListenerWithUserData AudioSessionSetActive
        AudioSessionSetActiveWithFlags AudioSessionSetProperty
        """)
        add("CFNetwork", "9.0", "CFFTPStream.h", """
        CFFTPCreateParsedResourceListing CFReadStreamCreateWithFTPURL CFWriteStreamCreateWithFTPURL
        """)
        add("CFNetwork", "9.0", "CFHTTPStream.h", """
        CFReadStreamCreateForHTTPRequest CFReadStreamCreateForStreamedHTTPRequest
        """)
        add("CFNetwork", "11.0", "CFNetDiagnostics.h", """
        CFNetDiagnosticCopyNetworkStatusPassively CFNetDiagnosticCreateWithStreams CFNetDiagnosticCreateWithURL
        CFNetDiagnosticDiagnoseProblemInteractively CFNetDiagnosticSetName CFNetDiagnosticStatus
        """)
        add("CoreFoundation", "8.0", "CFDate.h", """
        CFAbsoluteTimeAddGregorianUnits CFAbsoluteTimeGetDayOfWeek CFAbsoluteTimeGetDayOfYear
        CFAbsoluteTimeGetDifferenceAsGregorianUnits CFAbsoluteTimeGetGregorianDate CFAbsoluteTimeGetWeekOfYear
        CFGregorianDate CFGregorianDateGetAbsoluteTime CFGregorianDateIsValid CFGregorianUnits
        """)
        add("CoreFoundation", "27.0", "CFPlugIn.h", """
        CFPlugInInstanceCreateWithInstanceDataSize CFPlugInInstanceGetFactoryName
        CFPlugInInstanceGetInstanceData CFPlugInInstanceGetInterfaceFunctionTable CFPlugInInstanceGetTypeID
        """)
        add("CoreFoundation", "7.0", "CFPreferences.h", """
        CFPreferencesCopyApplicationList
        """)
        add("CoreFoundation", "8.0", "CFPropertyList.h", """
        CFPropertyListCreateFromStream CFPropertyListCreateFromXMLData CFPropertyListCreateXMLData
        CFPropertyListWriteToStream
        """)
        add("CoreFoundation", "7.0", "CFURL.h", """
        CFURLCreateFromFSRef CFURLGetFSRef
        """)
        add("CoreFoundation", "9.0", "CFURL.h", """
        CFURLCreateStringByAddingPercentEscapes CFURLCreateStringByReplacingPercentEscapesUsingEncoding
        """)
        add("CoreFoundation", "13.0", "CFURL.h", """
        CFURLCopyParameterString
        """)
        add("CoreFoundation", "7.0", "CFURLAccess.h", """
        CFURLCreateDataAndPropertiesFromResource CFURLCreatePropertyFromResource CFURLDestroyResource
        CFURLWriteDataAndPropertiesToResource
        """)
        add("CoreFoundation", "5.0", "CFURLEnumerator.h", """
        CFURLEnumeratorGetSourceDidChange
        """)
        add("CoreGraphics", "11.0", "CGColorSpace.h", """
        CGColorSpaceCopyICCProfile CGColorSpaceCreateWithICCProfile
        """)
        add("CoreGraphics", "15.0", "CGColorSpace.h", """
        CGColorSpaceCreateWithPlatformColorSpace
        """)
        add("CoreGraphics", "7.0", "CGContext.h", """
        CGContextSelectFont CGContextShowGlyphs CGContextShowGlyphsAtPoint CGContextShowGlyphsWithAdvances
        CGContextShowText CGContextShowTextAtPoint
        """)
        add("CoreLocation", "26.0", "CLGeocoder.h", """
        CLGeocoder
        """)
        add("CoreMedia", "18.0", "CMBufferQueue.h", """
        CMBufferQueueGetHead
        """)
        add("CoreMedia", "8.0", "CMSync.h", """
        CMTimebaseCreateWithMasterClock CMTimebaseCreateWithMasterTimebase CMTimebaseSetMasterClock
        CMTimebaseSetMasterTimebase
        """)
        add("CoreMedia", "9.0", "CMSync.h", """
        CMTimebaseCopyMaster CMTimebaseCopyMasterClock CMTimebaseCopyMasterTimebase
        CMTimebaseCopyUltimateMasterClock CMTimebaseGetMaster CMTimebaseGetMasterClock
        CMTimebaseGetMasterTimebase CMTimebaseGetUltimateMasterClock
        """)
        add("CoreMotion", "8.0", "CMStepCounter.h", """
        CMStepCounter
        """)
        add("CoreServices", "14.0", "UTType.h", """
        UTTypeCopyDeclaringBundleURL
        """)
        add("CoreServices", "15.0", "UTType.h", """
        UTTypeConformsTo UTTypeCopyAllTagsWithClass UTTypeCopyDeclaration UTTypeCopyDescription
        UTTypeCopyPreferredTagWithClass UTTypeCreateAllIdentifiersForTag UTTypeCreatePreferredIdentifierForTag
        UTTypeEqual UTTypeIsDeclared UTTypeIsDynamic
        """)
        add("CoreVideo", "15.0", "CVBuffer.h", """
        CVBufferGetAttachment CVBufferGetAttachments
        """)
        add("CoreVideo", "12.0", "CVOpenGLESTexture.h", """
        CVOpenGLESTextureGetCleanTexCoords CVOpenGLESTextureGetName CVOpenGLESTextureGetTarget
        CVOpenGLESTextureGetTypeID CVOpenGLESTextureIsFlipped
        """)
        add("CoreVideo", "12.0", "CVOpenGLESTextureCache.h", """
        CVOpenGLESTextureCacheCreate CVOpenGLESTextureCacheCreateTextureFromImage CVOpenGLESTextureCacheFlush
        CVOpenGLESTextureCacheGetTypeID
        """)
        add("Foundation", "27.0", "NSBundle.h", """
        NSBundleResourceRequest
        """)
        add("Foundation", "17.0", "NSMorphology.h", """
        NSMorphologyCustomPronoun
        """)
        add("Foundation", "6.0", "NSObject.h", """
        NSCopyObject
        """)
        add("Foundation", "6.0", "NSZone.h", """
        NSRealMemoryAvailable
        """)
        add("GLKit", "12.0", "GLKBaseEffect.h", """
        GLKBaseEffect
        """)
        add("GLKit", "12.0", "GLKEffectProperty.h", """
        GLKEffectProperty
        """)
        add("GLKit", "12.0", "GLKEffectPropertyFog.h", """
        GLKEffectPropertyFog
        """)
        add("GLKit", "12.0", "GLKEffectPropertyLight.h", """
        GLKEffectPropertyLight
        """)
        add("GLKit", "12.0", "GLKEffectPropertyMaterial.h", """
        GLKEffectPropertyMaterial
        """)
        add("GLKit", "12.0", "GLKEffectPropertyTexture.h", """
        GLKEffectPropertyTexture
        """)
        add("GLKit", "12.0", "GLKEffectPropertyTransform.h", """
        GLKEffectPropertyTransform
        """)
        add("GLKit", "12.0", "GLKModel.h", """
        GLKMesh GLKMeshBuffer GLKMeshBufferAllocator GLKSubmesh
        """)
        add("GLKit", "12.0", "GLKReflectionMapEffect.h", """
        GLKReflectionMapEffect
        """)
        add("GLKit", "12.0", "GLKSkyboxEffect.h", """
        GLKSkyboxEffect
        """)
        add("GLKit", "12.0", "GLKTextureLoader.h", """
        GLKTextureInfo GLKTextureLoader
        """)
        add("GLKit", "12.0", "GLKView.h", """
        GLKView
        """)
        add("GLKit", "12.0", "GLKViewController.h", """
        GLKViewController
        """)
        add("GameController", "13.0", "GCExtendedGamepadSnapshot.h", """
        GCExtendedGamepadSnapShotDataV100 GCExtendedGamepadSnapShotDataV100FromNSData GCExtendedGamepadSnapshot
        GCExtendedGamepadSnapshotData GCExtendedGamepadSnapshotDataFromNSData
        NSDataFromGCExtendedGamepadSnapShotDataV100 NSDataFromGCExtendedGamepadSnapshotData
        """)
        add("GameController", "10.0", "GCGamepad.h", """
        GCGamepad
        """)
        add("GameController", "13.0", "GCGamepadSnapshot.h", """
        GCGamepadSnapShotDataV100 GCGamepadSnapShotDataV100FromNSData GCGamepadSnapshot
        NSDataFromGCGamepadSnapShotDataV100
        """)
        add("GameController", "13.0", "GCMicroGamepadSnapshot.h", """
        GCMicroGamepadSnapShotDataV100 GCMicroGamepadSnapShotDataV100FromNSData GCMicroGamepadSnapshot
        GCMicroGamepadSnapshotData GCMicroGamepadSnapshotDataFromNSData NSDataFromGCMicroGamepadSnapShotDataV100
        NSDataFromGCMicroGamepadSnapshotData
        """)
        add("GameKit", "7.0", "GKAchievementViewController.h", """
        GKAchievementViewController
        """)
        add("GameKit", "17.0", "GKChallenge.h", """
        GKChallengeComposeCompletionBlock
        """)
        add("GameKit", "26.0", "GKChallenge.h", """
        GKAchievementChallenge GKChallenge GKChallengeComposeHandler GKScoreChallenge
        """)
        add("GameKit", "7.0", "GKChallengeEventHandler.h", """
        GKChallengeEventHandler
        """)
        add("GameKit", "12.0", "GKCloudPlayer.h", """
        GKCloudPlayer
        """)
        add("GameKit", "10.0", "GKFriendRequestComposeViewController.h", """
        GKFriendRequestComposeViewController
        """)
        add("GameKit", "26.0", "GKGameCenterViewController.h", """
        GKGameCenterViewController
        """)
        add("GameKit", "12.0", "GKGameSession.h", """
        GKGameSession
        """)
        add("GameKit", "7.0", "GKLeaderboardViewController.h", """
        GKLeaderboardViewController
        """)
        add("GameKit", "17.0", "GKMatchmaker.h", """
        GKInviteeResponse
        """)
        add("GameKit", "17.0", "GKNotificationBanner.h", """
        GKNotificationBanner
        """)
        add("GameKit", "7.0", "GKPeerPickerController.h", """
        GKPeerPickerController
        """)
        add("GameKit", "14.0", "GKScore.h", """
        GKScore
        """)
        add("GameKit", "7.0", "GKSession.h", """
        GKSession
        """)
        add("GameKit", "7.0", "GKTurnBasedMatch.h", """
        GKTurnBasedEventHandler
        """)
        add("GameKit", "18.0", "GKVoiceChat.h", """
        GKVoiceChat
        """)
        add("GameKit", "7.0", "GKVoiceChatService.h", """
        GKVoiceChatService
        """)
        add("HealthKit", "13.0", "HKCumulativeQuantitySeriesSample.h", """
        HKCumulativeQuantitySeriesSample
        """)
        add("MapKit", "13.0", "MKCircleView.h", """
        MKCircleView
        """)
        add("MapKit", "13.0", "MKOverlayPathView.h", """
        MKOverlayPathView
        """)
        add("MapKit", "13.0", "MKOverlayView.h", """
        MKOverlayView
        """)
        add("MapKit", "16.0", "MKPinAnnotationView.h", """
        MKPinAnnotationView
        """)
        add("MapKit", "26.0", "MKPlacemark.h", """
        MKPlacemark
        """)
        add("MapKit", "13.0", "MKPolygonView.h", """
        MKPolygonView
        """)
        add("MapKit", "13.0", "MKPolylineView.h", """
        MKPolylineView
        """)
        add("MapKit", "5.0", "MKReverseGeocoder.h", """
        MKReverseGeocoder
        """)
        add("MediaPlayer", "9.0", "MPMoviePlayerController.h", """
        MPMovieAccessLog MPMovieAccessLogEvent MPMovieControlStyle MPMovieErrorLog MPMovieErrorLogEvent
        MPMovieFinishReason MPMovieLoadState MPMovieMediaTypeMask MPMoviePlaybackState MPMoviePlayerController
        MPMovieRepeatMode MPMovieScalingMode MPMovieSourceType MPMovieTimeOption MPTimedMetadata
        """)
        add("MediaPlayer", "9.0", "MPMoviePlayerViewController.h", """
        MPMoviePlayerViewController
        """)
        add("MediaPlayer", "14.0", "MPPlayableContentManager.h", """
        MPPlayableContentManager
        """)
        add("MediaPlayer", "14.0", "MPPlayableContentManagerContext.h", """
        MPPlayableContentManagerContext
        """)
        add("MediaPlayer", "11.3", "MPVolumeSettings.h", """
        MPVolumeSettingsAlertHide MPVolumeSettingsAlertIsVisible MPVolumeSettingsAlertShow
        """)
        add("Metal", "16.0", "MTLArgument.h", """
        MTLArgument
        """)
        add("Metal", "17.0", "MTLArgument.h", """
        MTLArgumentAccess
        """)
        add("Metal", "16.0", "MTLLibrary.h", """
        MTLAutoreleasedArgument
        """)
        add("OpenGLES", "12.0", "EAGL.h", """
        EAGLContext EAGLGetVersion EAGLSharegroup
        """)
        add("OpenGLES", "12.0", "ES2/gl.h", """
        glActiveTexture glAttachShader glBindAttribLocation glBindBuffer glBindFramebuffer glBindRenderbuffer
        glBindTexture glBlendColor glBlendEquation glBlendEquationSeparate glBlendFunc glBlendFuncSeparate
        glBufferData glBufferSubData glCheckFramebufferStatus glClear glClearColor glClearDepthf glClearStencil
        glColorMask glCompileShader glCompressedTexImage2D glCompressedTexSubImage2D glCopyTexImage2D
        glCopyTexSubImage2D glCreateProgram glCreateShader glCullFace glDeleteBuffers glDeleteFramebuffers
        glDeleteProgram glDeleteRenderbuffers glDeleteShader glDeleteTextures glDepthFunc glDepthMask
        glDepthRangef glDetachShader glDisable glDisableVertexAttribArray glDrawArrays glDrawElements glEnable
        glEnableVertexAttribArray glFinish glFlush glFramebufferRenderbuffer glFramebufferTexture2D glFrontFace
        glGenBuffers glGenFramebuffers glGenRenderbuffers glGenTextures glGenerateMipmap glGetActiveAttrib
        glGetActiveUniform glGetAttachedShaders glGetAttribLocation glGetBooleanv glGetBufferParameteriv
        glGetError glGetFloatv glGetFramebufferAttachmentParameteriv glGetIntegerv glGetProgramInfoLog
        glGetProgramiv glGetRenderbufferParameteriv glGetShaderInfoLog glGetShaderPrecisionFormat
        glGetShaderSource glGetShaderiv glGetString glGetTexParameterfv glGetTexParameteriv glGetUniformLocation
        glGetUniformfv glGetUniformiv glGetVertexAttribPointerv glGetVertexAttribfv glGetVertexAttribiv glHint
        glIsBuffer glIsEnabled glIsFramebuffer glIsProgram glIsRenderbuffer glIsShader glIsTexture glLineWidth
        glLinkProgram glPixelStorei glPolygonOffset glReadPixels glReleaseShaderCompiler glRenderbufferStorage
        glSampleCoverage glScissor glShaderBinary glShaderSource glStencilFunc glStencilFuncSeparate
        glStencilMask glStencilMaskSeparate glStencilOp glStencilOpSeparate glTexImage2D glTexParameterf
        glTexParameterfv glTexParameteri glTexParameteriv glTexSubImage2D glUniform1f glUniform1fv glUniform1i
        glUniform1iv glUniform2f glUniform2fv glUniform2i glUniform2iv glUniform3f glUniform3fv glUniform3i
        glUniform3iv glUniform4f glUniform4fv glUniform4i glUniform4iv glUniformMatrix2fv glUniformMatrix3fv
        glUniformMatrix4fv glUseProgram glValidateProgram glVertexAttrib1f glVertexAttrib1fv glVertexAttrib2f
        glVertexAttrib2fv glVertexAttrib3f glVertexAttrib3fv glVertexAttrib4f glVertexAttrib4fv
        glVertexAttribPointer glViewport
        """)
        add("QuartzCore", "12.0", "CAEAGLLayer.h", """
        CAEAGLLayer
        """)
        add("SafariServices", "12.0", "SFAuthenticationSession.h", """
        SFAuthenticationSession
        """)
        add("Security", "11.0", "SecCertificate.h", """
        SecCertificateCopySerialNumber
        """)
        add("Security", "12.0", "SecCertificate.h", """
        SecCertificateCopyPublicKey
        """)
        add("Security", "15.0", "SecKey.h", """
        SecKeyDecrypt SecKeyEncrypt SecKeyGeneratePair SecKeyRawSign SecKeyRawVerify
        """)
        add("Security", "13.0", "SecProtocolMetadata.h", """
        sec_protocol_metadata_get_negotiated_ciphersuite sec_protocol_metadata_get_negotiated_protocol_version
        """)
        add("Security", "18.5", "SecProtocolMetadata.h", """
        sec_protocol_metadata_get_negotiated_protocol sec_protocol_metadata_get_server_name
        """)
        add("Security", "13.0", "SecProtocolOptions.h", """
        sec_protocol_options_add_tls_ciphersuite sec_protocol_options_add_tls_ciphersuite_group
        sec_protocol_options_set_tls_diffie_hellman_parameters sec_protocol_options_set_tls_max_version
        sec_protocol_options_set_tls_min_version
        """)
        add("Security", "14.0", "SecSharedCredential.h", """
        SecRequestSharedWebCredential
        """)
        add("Security", "26.2", "SecSharedCredential.h", """
        SecAddSharedWebCredential
        """)
        add("Security", "13.0", "SecTrust.h", """
        SecTrustEvaluate SecTrustEvaluateAsync
        """)
        add("Security", "14.0", "SecTrust.h", """
        SecTrustCopyPublicKey
        """)
        add("Security", "15.0", "SecTrust.h", """
        SecTrustCopyProperties SecTrustGetCertificateAtIndex
        """)
        add("Security", "9.0", "SecureTransport.h", """
        SSLSetEncryptionCertificate
        """)
        add("Security", "13.0", "SecureTransport.h", """
        SSLAddDistinguishedName SSLClose SSLContextGetTypeID SSLCopyALPNProtocols SSLCopyDistinguishedNames
        SSLCopyPeerTrust SSLCopyRequestedPeerName SSLCopyRequestedPeerNameLength SSLCreateContext
        SSLGetBufferedReadSize SSLGetClientCertificateState SSLGetConnection SSLGetDatagramWriteSize
        SSLGetEnabledCiphers SSLGetMaxDatagramRecordSize SSLGetNegotiatedCipher SSLGetNegotiatedProtocolVersion
        SSLGetNumberEnabledCiphers SSLGetNumberSupportedCiphers SSLGetPeerDomainName SSLGetPeerDomainNameLength
        SSLGetPeerID SSLGetProtocolVersionMax SSLGetProtocolVersionMin SSLGetSessionOption SSLGetSessionState
        SSLGetSupportedCiphers SSLHandshake SSLReHandshake SSLRead SSLSetALPNProtocols SSLSetCertificate
        SSLSetClientSideAuthenticate SSLSetConnection SSLSetDatagramHelloCookie SSLSetEnabledCiphers SSLSetError
        SSLSetIOFuncs SSLSetMaxDatagramRecordSize SSLSetOCSPResponse SSLSetPeerDomainName SSLSetPeerID
        SSLSetProtocolVersionMax SSLSetProtocolVersionMin SSLSetSessionConfig SSLSetSessionOption
        SSLSetSessionTicketsEnabled SSLWrite
        """)
        add("StoreKit", "18.0", "SKCloudServiceController.h", """
        SKCloudServiceController
        """)
        add("StoreKit", "18.0", "SKCloudServiceSetupViewController.h", """
        SKCloudServiceSetupViewController
        """)
        add("StoreKit", "16.0", "SKDownload.h", """
        SKDownload
        """)
        add("StoreKit", "18.0", "SKPayment.h", """
        SKMutablePayment SKPayment
        """)
        add("StoreKit", "18.0", "SKPaymentDiscount.h", """
        SKPaymentDiscount
        """)
        add("StoreKit", "18.0", "SKPaymentQueue.h", """
        SKPaymentQueue
        """)
        add("StoreKit", "18.0", "SKPaymentTransaction.h", """
        SKPaymentTransaction
        """)
        add("StoreKit", "18.0", "SKProduct.h", """
        SKProduct SKProductSubscriptionPeriod
        """)
        add("StoreKit", "18.0", "SKProductDiscount.h", """
        SKProductDiscount
        """)
        add("StoreKit", "18.0", "SKProductStorePromotionController.h", """
        SKProductStorePromotionController
        """)
        add("StoreKit", "18.0", "SKProductsRequest.h", """
        SKProductsRequest SKProductsResponse
        """)
        add("StoreKit", "18.0", "SKReceiptRefreshRequest.h", """
        SKReceiptRefreshRequest
        """)
        add("StoreKit", "18.0", "SKRequest.h", """
        SKRequest
        """)
        add("StoreKit", "18.0", "SKStoreReviewController.h", """
        SKStoreReviewController
        """)
        add("StoreKit", "18.0", "SKStorefront.h", """
        SKStorefront
        """)
        add("SystemConfiguration", "17.4", "SCNetworkReachability.h", """
        SCNetworkReachabilityCreateWithAddress SCNetworkReachabilityCreateWithAddressPair
        SCNetworkReachabilityCreateWithName SCNetworkReachabilityGetFlags SCNetworkReachabilityGetTypeID
        SCNetworkReachabilityScheduleWithRunLoop SCNetworkReachabilitySetCallback
        SCNetworkReachabilitySetDispatchQueue SCNetworkReachabilityUnscheduleFromRunLoop
        """)
        add("UIKit", "5.0", "UIAccelerometer.h", """
        UIAcceleration UIAccelerometer
        """)
        add("UIKit", "13.0", "UIAccelerometer.h", """
        UIAccelerationValue
        """)
        add("UIKit", "26.1", "UIAccessibility.h", """
        UIAccessibilityButtonShapesEnabled
        """)
        add("UIKit", "8.3", "UIActionSheet.h", """
        UIActionSheet
        """)
        add("UIKit", "9.0", "UIAlertView.h", """
        UIAlertView
        """)
        add("UIKit", "26.0", "UIApplication.h", """
        UIApplicationOpenURLOptionsKey
        """)
        add("UIKit", "13.0", "UIDevice.h", """
        UI_USER_INTERFACE_IDIOM
        """)
        add("UIKit", "11.0", "UIDocumentMenuViewController.h", """
        UIDocumentMenuViewController
        """)
        add("UIKit", "14.0", "UIDocumentPickerExtensionViewController.h", """
        UIDocumentPickerExtensionViewController
        """)
        add("UIKit", "10.0", "UILocalNotification.h", """
        UILocalNotification
        """)
        add("UIKit", "16.0", "UIMenuController.h", """
        UIMenuController UIMenuItem
        """)
        add("UIKit", "9.0", "UIPopoverController.h", """
        UIPopoverController
        """)
        add("UIKit", "8.0", "UISearchDisplayController.h", """
        UISearchDisplayController
        """)
        add("UIKit", "9.0", "UIStoryboardPopoverSegue.h", """
        UIStoryboardPopoverSegue
        """)
        add("UIKit", "13.0", "UITableView.h", """
        UITableViewRowAction
        """)
        add("UIKit", "13.0", "UITextInput.h", """
        UITextWritingDirection
        """)
        add("UIKit", "10.0", "UIUserNotificationSettings.h", """
        UIMutableUserNotificationAction UIMutableUserNotificationCategory UIUserNotificationAction
        UIUserNotificationCategory UIUserNotificationSettings
        """)
        add("UIKit", "13.0", "UIViewController.h", """
        UIPreviewAction UIPreviewActionGroup
        """)
        add("UIKit", "12.0", "UIWebView.h", """
        UIWebView
        """)
        add("UIKit", "17.0", "UIWindowSceneActivationRequestOptions.h", """
        UIWindowScenePresentationStyle
        """)
        add("WebKit", "13.0", "WKPreviewElementInfo.h", """
        WKPreviewElementInfo
        """)
        add("WebKit", "15.0", "WKProcessPool.h", """
        WKProcessPool
        """)
        return result
    }()

    /// Candidates outside the table have no verified deprecation version.
    private static let unverifiedCandidatePattern = #"UIWebView(?:Delegate)?|UIAlertView|UIActionSheet|ABAddressBook\w*|UISearchDisplayController"#

    static let sourcePattern: String = {
        let names = entries.keys.sorted().map { NSRegularExpression.escapedPattern(for: $0) }
        return #"\b(?:"# + (names + [unverifiedCandidatePattern]).joined(separator: "|") + #")\b"#
    }()
}
