#pragma once

#define ARRAY_LEN(arr) (sizeof(arr) / sizeof((arr)[0]))

// 仅用于数组，视图借用原数组的存储
#define ARRAY_VIEW(arr) { .items = (arr), .count = ARRAY_LEN(arr) }

// 内联数组在文件作用域具有静态存储期，在块作用域只存活到该块结束
#define ARRAY_VIEW_OF(type, ...) ARRAY_VIEW(((type[]){__VA_ARGS__}))
