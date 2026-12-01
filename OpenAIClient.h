#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, AIProvider) {
    AIProviderGemini,
    AIProviderOpenAI,
    AIProviderOllama,
};

NSString *AIProviderName(AIProvider provider);
NSString *AIProviderDefaultModel(AIProvider provider);

@interface AIClient : NSObject
- (NSURLSessionDataTask *)answerForModel:(NSString *)model
                               provider:(AIProvider)provider
                                    key:(nullable NSString *)key
                           instructions:(NSString *)instructions
                                  turns:(NSArray<NSDictionary *> *)turns
                                partial:(void (^)(NSString *))partial
                             completion:(void (^)(NSString * _Nullable, NSString * _Nullable))completion;
@end

NSString * _Nullable LoadAPIKey(AIProvider provider);
BOOL SaveAPIKey(AIProvider provider, NSString *key);

NS_ASSUME_NONNULL_END
