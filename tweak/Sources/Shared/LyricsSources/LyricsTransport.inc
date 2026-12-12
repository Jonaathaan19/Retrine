#pragma mark - the requests the sources share

// Aggregate diagnostics only. Selection and recovery use invocation-private contexts.
static _Atomic NSUInteger sg_failures;

NSUInteger SGLyricsFailures(void) {
    return atomic_load(&sg_failures);
}

void SGLyricsNoteReply(NSURLResponse *response, NSError *error) {
    if (SGLyricsReplyFailed(response, error)) atomic_fetch_add(&sg_failures, 1);
}

NSURL *SGLyricsURL(NSString *base, NSDictionary<NSString *, NSString *> *query) {
    NSURLComponents *url = [NSURLComponents componentsWithString:base];
    NSMutableArray<NSURLQueryItem *> *items = [NSMutableArray array];
    [query enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *value, BOOL *stop) {
        [items addObject:[NSURLQueryItem queryItemWithName:name value:value]];
    }];
    url.queryItems = items;
    return url.URL;
}

static NSMutableURLRequest *requestFor(NSURL *url, NSDictionary<NSString *, NSString *> *headers) {
    if (!url) return nil;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:kTimeout];
    SGLyricsMarkRequest(request);
    [headers enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *value, BOOL *stop) {
        [request setValue:value forHTTPHeaderField:name];
    }];
    return request;
}

// Raw transport completion stays off main. The public helpers decode/transform here and only
// deliver the finished value to main, where provider caches and the source walk still live.
static void sendForReply(SGLyricsRequestContext *context, NSURLRequest *request, NSTimeInterval resourceTimeout, void (^done)(NSData *body, NSHTTPURLResponse *response)) {
    if (context.cancelled) return;
    if (!request) {
        [context noteFailure:YES];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            if (!context.cancelled) done(nil, nil);
        });
        return;
    }
    NSURL *url = request.URL;
    if (SGLyricsRemotePathBlocked()) {
        [context noteFailure:YES];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            if (!context.cancelled) done(nil, nil);
        });
        return;
    }
    if (SGLyricsSkipRateLimitedHost(context, url)) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            if (!context.cancelled) done(nil, nil);
        });
        return;
    }
    NSURLSessionDataTask *task = SGBoundedRequestTask(request, resourceTimeout, ^(NSData *data, NSURLResponse *response, NSError *error) {
        if (context.cancelled) return;
        NSHTTPURLResponse *reply = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
        SGLyricsNoteReply(response, error);
        [context noteResponse:response error:error];
        if (error || reply.statusCode >= 400) SGLog(@"lyrics: %@ answered %ld, error %@ (%ld)", url.host, (long)reply.statusCode, error.domain, (long)error.code);
        if (!error && reply.statusCode >= 200 && reply.statusCode < 300 && !data.length)
            [context noteFailure:YES];
        done(error ? nil : data, reply);
    });
    if (!context || [context trackTask:task]) [task resume];
}

static void send(SGLyricsRequestContext *context, NSURLRequest *request, void (^done)(NSData *body)) {
    sendForReply(context, request, 0, ^(NSData *body, NSHTTPURLResponse *reply) {
        if (reply.statusCode == 404) [context noteFailure:YES];
        done(reply.statusCode >= 400 ? nil : body);
    });
}

static id jsonIn(NSData *body) {
    return body.length ? [NSJSONSerialization JSONObjectWithData:body options:0 error:nil] : nil;
}

void SGLyricsGetJSON(NSURL *url, NSDictionary<NSString *, NSString *> *headers, void (^done)(id root)) {
    SGLyricsGetJSONIn(nil, url, headers, done);
}
void SGLyricsGetJSONIn(SGLyricsRequestContext *context, NSURL *url, NSDictionary *headers, void (^done)(id)) {
    SGLyricsGetJSONTransformIn(context, url, headers, nil, done);
}

void SGLyricsGetJSONTransform(NSURL *url, NSDictionary<NSString *, NSString *> *headers,
                              id (^transform)(id), void (^done)(id)) {
    SGLyricsGetJSONTransformIn(nil, url, headers, transform, done);
}
void SGLyricsGetJSONTransformIn(SGLyricsRequestContext *context, NSURL *url, NSDictionary *headers,
                                id (^transform)(id), void (^done)(id)) {
    send(context, requestFor(url, headers), ^(NSData *body) {
        if (context.cancelled) return;
        SGLyricsTransform(^id {
            if (context.cancelled) return nil;
            id root = jsonIn(body);
            if (body.length && !root) [context noteFailure:YES];
            return transform ? transform(root) : root;
        }, ^(id value) { if (!context.cancelled) done(value); });
    });
}

void SGLyricsGetJSONReply(NSURL *url, NSDictionary<NSString *, NSString *> *headers, void (^done)(id root, NSHTTPURLResponse *response)) {
    SGLyricsGetJSONReplyIn(nil, url, headers, done);
}
void SGLyricsGetJSONReplyIn(SGLyricsRequestContext *context, NSURL *url, NSDictionary *headers, void (^done)(id, NSHTTPURLResponse *)) {
    sendForReply(context, requestFor(url, headers), 0, ^(NSData *body, NSHTTPURLResponse *reply) {
        if (context.cancelled) return;
        id root = jsonIn(body);
        if (reply.statusCode >= 200 && reply.statusCode < 300 && !root) [context noteFailure:YES];
        dispatch_async(dispatch_get_main_queue(), ^{ if (!context.cancelled) done(root, reply); });
    });
}

void SGLyricsGetText(NSURL *url, void (^done)(NSString *text)) {
    SGLyricsGetTextIn(nil, url, done);
}
void SGLyricsGetTextIn(SGLyricsRequestContext *context, NSURL *url, void (^done)(NSString *)) {
    SGLyricsGetTextTransformIn(context, url, nil, done);
}

void SGLyricsGetTextTransform(NSURL *url, id (^transform)(NSString *), void (^done)(id)) {
    SGLyricsGetTextTransformIn(nil, url, transform, done);
}
void SGLyricsGetTextTransformIn(SGLyricsRequestContext *context, NSURL *url, id (^transform)(NSString *), void (^done)(id)) {
    send(context, requestFor(url, nil), ^(NSData *body) {
        if (context.cancelled) return;
        SGLyricsTransform(^id {
            if (context.cancelled) return nil;
            NSString *text = body.length ? [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] : nil;
            if (body.length && !text) [context noteFailure:YES];
            return transform ? transform(text) : text;
        }, ^(id value) { if (!context.cancelled) done(value); });
    });
}

void SGLyricsPostJSON(NSURL *url, NSDictionary<NSString *, NSString *> *headers, id body, void (^done)(id root)) {
    SGLyricsPostJSONTransform(url, headers, body, nil, done);
}

void SGLyricsPostJSONTransform(NSURL *url, NSDictionary<NSString *, NSString *> *headers, id body,
                               id (^transform)(id), void (^done)(id)) {
    SGLyricsPostJSONTransformIn(nil, url, headers, body, transform, done);
}
void SGLyricsPostJSONTransformIn(SGLyricsRequestContext *context, NSURL *url, NSDictionary *headers, id body,
                                id (^transform)(id), void (^done)(id)) {
    if (context.cancelled) return;
    NSData *written = [NSJSONSerialization isValidJSONObject:body]
        ? [NSJSONSerialization dataWithJSONObject:body options:0 error:nil] : nil;
    NSMutableURLRequest *request = written ? requestFor(url, headers) : nil;
    request.HTTPMethod = @"POST";
    request.HTTPBody = written;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    send(context, request, ^(NSData *answer) {
        if (context.cancelled) return;
        SGLyricsTransform(^id {
            if (context.cancelled) return nil;
            id root = jsonIn(answer);
            if (answer.length && !root) [context noteFailure:YES];
            return transform ? transform(root) : root;
        }, ^(id value) { if (!context.cancelled) done(value); });
    });
}

void SGLyricsSourceRequest(NSURL *url, NSDictionary<NSString *, NSString *> *headers, NSData *body,
                           void (^done)(NSData *, NSInteger)) {
    SGLyricsSourceRequestIn(nil, url, headers, body, done);
}
void SGLyricsSourceRequestIn(SGLyricsRequestContext *context, NSURL *url, NSDictionary *headers, NSData *body,
                            void (^done)(NSData *, NSInteger)) {
    if (context.cancelled) return;
    NSMutableURLRequest *request = requestFor(url, headers);
    // HTTPS, or the one plain HTTP host the allowlist names (ALSong).
    if (!request || !([url.scheme isEqualToString:@"https"] || SGLyricsProviderURLAllowed(url))) {
        [context noteFailure:YES];
        dispatch_async(dispatch_get_main_queue(), ^{ if (!context.cancelled) done(nil, 0); });
        return;
    }
    request.HTTPShouldHandleCookies = NO;
    if (body) { request.HTTPMethod = @"POST"; request.HTTPBody = body; }
    sendForReply(context, request, kTimeout, ^(NSData *data, NSHTTPURLResponse *reply) {
        dispatch_async(dispatch_get_main_queue(), ^{ if (!context.cancelled) done(data, reply.statusCode); });
    });
}
