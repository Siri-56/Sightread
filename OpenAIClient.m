#import "OpenAIClient.h"
#import <Security/Security.h>

NSString *AIProviderName(AIProvider provider) {
    switch (provider) {
        case AIProviderGemini: return @"Gemini";
        case AIProviderOpenAI: return @"OpenAI";
        case AIProviderOllama: return @"Local Ollama";
    }
}

NSString *AIProviderDefaultModel(AIProvider provider) {
    switch (provider) {
        case AIProviderGemini: return @"gemini-3.1-flash-lite";
        case AIProviderOpenAI: return @"gpt-4.1-mini";
        case AIProviderOllama: return @"gemma3:4b";
    }
}

static NSDictionary *KeychainQuery(AIProvider provider) {
    NSString *service = provider == AIProviderGemini
        ? @"com.belowcamera.teleprompter.gemini" : @"com.belowcamera.teleprompter.openai";
    return @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: service,
        (__bridge id)kSecAttrAccount: @"api-key"
    };
}

NSString *LoadAPIKey(AIProvider provider) {
    NSMutableDictionary *query = [KeychainQuery(provider) mutableCopy];
    query[(__bridge id)kSecReturnData] = @YES;
    CFTypeRef result = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &result) != errSecSuccess) {
        return nil;
    }
    return [[NSString alloc] initWithData:CFBridgingRelease(result) encoding:NSUTF8StringEncoding];
}

BOOL SaveAPIKey(AIProvider provider, NSString *key) {
    NSDictionary *query = KeychainQuery(provider);
    if (!key.length) {
        OSStatus status = SecItemDelete((__bridge CFDictionaryRef)query);
        return status == errSecSuccess || status == errSecItemNotFound;
    }
    NSDictionary *attributes = @{
        (__bridge id)kSecValueData: [key dataUsingEncoding:NSUTF8StringEncoding]
    };
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query,
                                    (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = [query mutableCopy];
        [item addEntriesFromDictionary:attributes];
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    }
    return status == errSecSuccess;
}

static NSString *APIError(NSHTTPURLResponse *response, NSDictionary *payload) {
    NSInteger status = response.statusCode;
    NSDictionary *error = [payload[@"error"] isKindOfClass:NSDictionary.class] ? payload[@"error"] : @{};
    NSString *code = [error[@"code"] isKindOfClass:NSString.class] ? error[@"code"] : @"";
    NSString *type = [error[@"type"] isKindOfClass:NSString.class] ? error[@"type"] : @"";
    if (status == 401) return @"Check the OpenAI API key in Settings.";
    if (status == 403) return @"Your API project doesn’t have access to this model.";
    if (status == 404) return @"Check the model ID and your project’s access in Settings.";
    if (status == 429) {
        NSSet *billingErrors = [NSSet setWithArray:@[@"insufficient_quota", @"billing_hard_limit_reached",
                                                       @"billing_not_active", @"usage_limit_reached"]];
        if ([billingErrors containsObject:code] || [billingErrors containsObject:type]) {
            return @"OpenAI API quota is unavailable. Check API billing and your project’s usage limits.";
        }
        if ([code isEqualToString:@"rate_limit_exceeded"] || [type isEqualToString:@"rate_limit_exceeded"] ||
            [type isEqualToString:@"tokens"] || [type isEqualToString:@"requests"]) {
            NSString *retryAfter = [response valueForHTTPHeaderField:@"Retry-After"];
            NSInteger seconds = retryAfter.integerValue;
            if (seconds > 0 && seconds <= 86400) {
                return [NSString stringWithFormat:@"OpenAI’s rate limit was reached. Retry in %ld seconds.", (long)seconds];
            }
            if ([type isEqualToString:@"tokens"] ||
                [[response valueForHTTPHeaderField:@"x-ratelimit-remaining-tokens"] isEqualToString:@"0"]) {
                return @"OpenAI’s token rate limit was reached. Wait, then try a shorter question or start a new chat.";
            }
            return @"OpenAI’s request rate limit was reached. Wait briefly and try again. Check project limits if it persists.";
        }
        return @"OpenAI returned HTTP 429. Check your API project’s billing and rate limits.";
    }
    if (status == 413) return @"The request is too large. Try a smaller screenshot or start a new chat.";
    if (status == 400) return @"OpenAI rejected this request. Check that the model accepts text and images.";
    if (status >= 500) return @"OpenAI is temporarily unavailable. Try again shortly.";
    return [NSString stringWithFormat:@"OpenAI returned HTTP %ld.", (long)status];
}

static NSString *ResponseText(NSDictionary *payload) {
    NSMutableArray<NSString *> *text = [NSMutableArray array];
    if (![payload[@"output"] isKindOfClass:NSArray.class]) return nil;
    for (NSDictionary *item in payload[@"output"]) {
        if (![item isKindOfClass:NSDictionary.class] ||
            ![item[@"type"] isEqual:@"message"] ||
            ![item[@"content"] isKindOfClass:NSArray.class]) continue;
        for (NSDictionary *part in item[@"content"]) {
            if (![part isKindOfClass:NSDictionary.class]) continue;
            NSString *value = nil;
            if ([part[@"type"] isEqual:@"output_text"]) value = part[@"text"];
            if ([part[@"type"] isEqual:@"refusal"]) value = part[@"refusal"];
            if ([value isKindOfClass:NSString.class] && value.length) [text addObject:value];
        }
    }
    return text.count ? [text componentsJoinedByString:@"\n\n"] : nil;
}

static NSString *ProviderAPIError(AIProvider provider, NSHTTPURLResponse *response, NSDictionary *payload) {
    if (provider == AIProviderOpenAI) return APIError(response, payload);
    NSInteger status = response.statusCode;
    if (provider == AIProviderOllama) {
        if (status == 404) return @"Download the local model with ollama pull gemma3:4b, then try again.";
        return [NSString stringWithFormat:@"Local Ollama returned HTTP %ld. Check that gemma3:4b is installed.", (long)status];
    }

    if (status == 400 || status == 401 || status == 403) {
        return @"Gemini rejected the request. Check your Google AI Studio key, model, and project access.";
    }
    if (status == 404) return @"Gemini couldn’t find this model. Check the model ID in AI Settings.";
    if (status == 429) {
        return @"Gemini quota reached. Check your project’s free-tier limits or switch to Local Ollama.";
    }
    if (status >= 500) return @"Gemini is temporarily unavailable. Try again shortly.";
    return [NSString stringWithFormat:@"Gemini returned HTTP %ld.", (long)status];
}

static NSArray<NSDictionary *> *ChatMessages(NSArray<NSDictionary *> *turns, NSString *instructions) {
    NSMutableArray *messages = [NSMutableArray arrayWithObject:@{@"role": @"system", @"content": instructions}];
    for (NSDictionary *turn in turns) {
        if ([turn[@"role"] isEqual:@"assistant"]) {
            [messages addObject:turn];
            continue;
        }
        NSMutableArray *parts = [NSMutableArray array];
        for (NSDictionary *part in turn[@"content"]) {
            if ([part[@"type"] isEqual:@"input_text"]) {
                [parts addObject:@{@"type": @"text", @"text": part[@"text"]}];
            } else if ([part[@"type"] isEqual:@"input_image"]) {
                [parts addObject:@{@"type": @"image_url", @"image_url": @{@"url": part[@"image_url"]}}];
            }
        }
        [messages addObject:@{@"role": @"user", @"content": parts}];
    }
    return messages;
}

static NSDictionary *FirstChatChoice(NSDictionary *payload) {
    NSArray *choices = [payload[@"choices"] isKindOfClass:NSArray.class] ? payload[@"choices"] : nil;
    return [choices.firstObject isKindOfClass:NSDictionary.class] ? choices.firstObject : nil;
}

static NSDictionary *JSONPayload(NSData *data) {
    id value = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    // Some proxy and Gemini errors wrap the error object in an array.
    if ([value isKindOfClass:NSArray.class]) value = [value firstObject];
    return [value isKindOfClass:NSDictionary.class] ? value : @{};
}

static NSString *ConnectionError(AIProvider provider, NSError *error) {
    if (error.code == NSURLErrorTimedOut) return @"The request timed out. Send it again when ready.";
    if (provider == AIProviderOllama) return @"Couldn’t reach Local Ollama. Open the Ollama app and try again.";
    return [NSString stringWithFormat:@"Couldn’t reach %@. Check your connection.", AIProviderName(provider)];
}

@interface GeminiStream : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, copy) void (^partial)(NSString *);
@property (nonatomic, copy) void (^completion)(NSString *, NSString *);
@end

@implementation GeminiStream {
    NSMutableData *_pending;
    NSMutableString *_answer;
    NSString *_finishReason;
    BOOL _done;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _pending = [NSMutableData new];
        _answer = [NSMutableString new];
    }
    return self;
}

- (void)acceptLine:(NSData *)line {
    NSString *event = [[NSString alloc] initWithData:line encoding:NSUTF8StringEncoding];
    if (![event hasPrefix:@"data:"]) return;
    NSString *data = [[event substringFromIndex:5] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([data isEqualToString:@"[DONE]"]) {
        _done = YES;
        return;
    }
    NSDictionary *choice = FirstChatChoice(JSONPayload([data dataUsingEncoding:NSUTF8StringEncoding]));
    NSDictionary *delta = [choice[@"delta"] isKindOfClass:NSDictionary.class] ? choice[@"delta"] : nil;
    NSString *text = [delta[@"content"] isKindOfClass:NSString.class] ? delta[@"content"] : nil;
    if ([choice[@"finish_reason"] isKindOfClass:NSString.class]) _finishReason = choice[@"finish_reason"];
    if (text.length) [_answer appendString:text];
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    [_pending appendData:data];
    NSInteger status = ((NSHTTPURLResponse *)task.response).statusCode;
    if (status < 200 || status >= 300) return;

    NSUInteger previousLength = _answer.length;
    NSData *newline = [@"\n" dataUsingEncoding:NSUTF8StringEncoding];
    NSUInteger consumed = 0;
    while (consumed < _pending.length) {
        NSRange line = [_pending rangeOfData:newline options:0 range:NSMakeRange(consumed, _pending.length - consumed)];
        if (line.location == NSNotFound) break;
        [self acceptLine:[_pending subdataWithRange:NSMakeRange(consumed, line.location - consumed)]];
        consumed = NSMaxRange(line);
    }
    if (consumed) [_pending replaceBytesInRange:NSMakeRange(0, consumed) withBytes:NULL length:0];
    if (_answer.length != previousLength) {
        NSString *snapshot = [_answer copy];
        dispatch_async(dispatch_get_main_queue(), ^{ self.partial(snapshot); });
    }
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    NSHTTPURLResponse *response = (NSHTTPURLResponse *)task.response;
    NSString *answer = nil;
    NSString *message = nil;
    if (error) {
        message = ConnectionError(AIProviderGemini, error);
    } else if (response.statusCode < 200 || response.statusCode >= 300) {
        message = ProviderAPIError(AIProviderGemini, response, JSONPayload(_pending));
    } else {
        [self acceptLine:_pending];
        if (!_done && !_finishReason.length) {
            message = @"The Gemini reply was interrupted. Your draft is ready to resend.";
        } else if (_answer.length) {
            answer = [_answer copy];
            if ([_finishReason isEqualToString:@"length"]) message = @"The response ended early. Ask a shorter follow-up.";
        } else {
            message = @"Gemini returned no readable answer. Try again.";
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{ self.completion(answer, message); });
    [session finishTasksAndInvalidate];
}
@end

@implementation AIClient
- (NSURLSessionDataTask *)answerForModel:(NSString *)model
                               provider:(AIProvider)provider
                                    key:(NSString *)key
                           instructions:(NSString *)instructions
                                  turns:(NSArray<NSDictionary *> *)turns
                                partial:(void (^)(NSString *))partial
                             completion:(void (^)(NSString *, NSString *))completion {
    NSString *endpoint;
    switch (provider) {
        case AIProviderGemini:
            endpoint = @"https://generativelanguage.googleapis.com/v1beta/openai/chat/completions";
            break;
        case AIProviderOpenAI:
            endpoint = @"https://api.openai.com/v1/responses";
            break;
        case AIProviderOllama:
            endpoint = @"http://127.0.0.1:11434/v1/chat/completions";
            break;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:endpoint]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = provider == AIProviderOllama ? 240 : 90;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    if (provider != AIProviderOllama) {
        [request setValue:[@"Bearer " stringByAppendingString:key] forHTTPHeaderField:@"Authorization"];
    }

    NSString *systemPrompt = instructions.length ? instructions
        : @"Answer the user's question clearly. Use short paragraphs or simple bullet points that are easy to read aloud. Use plain text unless the user asks for another format.";
    NSMutableDictionary *body = [(
        provider == AIProviderOpenAI
        ? @{@"model": model, @"store": @NO, @"max_output_tokens": @2400,
            @"instructions": systemPrompt, @"input": turns}
        : @{@"model": model, @"messages": ChatMessages(turns, systemPrompt), @"max_tokens": @2400}) mutableCopy];
    if (provider == AIProviderGemini) {
        body[@"stream"] = @YES;
        if ([model isEqualToString:AIProviderDefaultModel(AIProviderGemini)]) body[@"reasoning_effort"] = @"minimal";
    }
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    if (provider == AIProviderGemini) {
        [request setValue:@"text/event-stream" forHTTPHeaderField:@"Accept"];
        GeminiStream *stream = [GeminiStream new];
        stream.partial = partial;
        stream.completion = completion;
        NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                            delegate:stream delegateQueue:nil];
        NSURLSessionDataTask *task = [session dataTaskWithRequest:request];
        [task resume];
        return task;
    }

    NSURLSessionDataTask *task = [NSURLSession.sharedSession
        dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSString *answer = nil;
            NSString *message = nil;
            if (error) {
                message = ConnectionError(provider, error);
            } else {
                NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
                NSInteger status = http.statusCode;
                NSDictionary *payload = JSONPayload(data);
                if (status < 200 || status >= 300) {
                    message = ProviderAPIError(provider, http, payload);
                } else {
                    BOOL incomplete = NO;
                    if (provider == AIProviderOpenAI) {
                        answer = ResponseText(payload);
                        incomplete = [payload[@"status"] isEqual:@"incomplete"];
                    } else {
                        NSDictionary *choice = FirstChatChoice(payload);
                        NSDictionary *reply = [choice[@"message"] isKindOfClass:NSDictionary.class] ? choice[@"message"] : nil;
                        if ([reply[@"content"] isKindOfClass:NSString.class]) answer = reply[@"content"];
                        incomplete = [choice[@"finish_reason"] isEqual:@"length"];
                    }
                    if (incomplete) {
                        message = @"The response ended early. Ask a shorter follow-up.";
                    } else if (!answer.length) {
                        message = [NSString stringWithFormat:@"%@ returned no readable answer. Try again.", AIProviderName(provider)];
                    }
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{ completion(answer, message); });
        }];
    [task resume];
    return task;
}
@end
